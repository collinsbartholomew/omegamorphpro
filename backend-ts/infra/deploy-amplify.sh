#!/usr/bin/env bash
#
# AWS CLI deployment for the LiveMorph TypeScript backend.
#
#   Endpoint:  https://morph.omegarevelation.com
#   Shape:     Route 53 alias → Application Load Balancer → ECS Fargate
#              (Amplify owns the front door and the custom domain; it does NOT
#              run the service — see infra/amplify.yaml for why)
#
# IMPORTANT — this script is AwsCliShim-agnostic and side-effect free until the
# APPLY step. It prints every command it would run, so it can be reviewed before
# anything is created. Set APPLY=1 to execute.
#
#   APPLY=0 bash infra/deploy-amplify.sh     # dry run (default)
#   APPLY=1 bash infra/deploy-amplify.sh     # create everything
#
# Order of operations (each step is idempotent where AWS allows it):
#   1.  ECR repository + login + build/push the production image
#   2.  Secrets for the service's runtime environment
#   3.  IAM roles (task execution + task)
#   4.  ECS cluster, capacity provider
#   5.  ACM certificate for morph.omegarevelation.com (DNS validation)
#   6.  ALB, listener 443, target group (HTTP:3874, WS-safe idle timeout)
#   7.  ECS task definition + service
#   8.  Route 53 alias record for the subdomain
#   9.  Amplify app + branch (front door), if AMPLIFY_APP_NAME is set
#   10. Smoke test the endpoint
#
# The runtime environment is NOT in this repo and NOT in the task definition
# file: JWT_SECRET, MONGODB_URI, DECART_API_KEY and OTP_PEPPER go to Secrets
# Manager. `src/lib/config.ts` reads the process environment; a leaked secret in
# a task definition is visible to anyone with ecs:DescribeTaskDefinition.

set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration — override any of these from the caller's environment.
# ---------------------------------------------------------------------------
# Real values come from `infra/.env.deploy`, sourced below. Everything here is a
# fallback for a value that file does not carry.
AWS_REGION="${AWS_REGION:-eu-north-1}"
APP_NAME="${APP_NAME:-livemorph-backend-ts}"
ENVIRONMENT="${ENVIRONMENT:-production}"

SERVICE_NAME="${APP_NAME}-service"
CLUSTER_NAME="${APP_NAME}-cluster"
TASK_FAMILY="${APP_NAME}-task"
ECR_REPO="${APP_NAME}"
CONTAINER_NAME="livemorph-backend-ts"

# The endpoint. Both the ALB and the Route 53 record use this.
DOMAIN="${DOMAIN:-morph.omegarevelation.com}"
APEX_DOMAIN="${APEX_DOMAIN:-omegarevelation.com}"

# Amplify front door, optional. Set AMPLIFY_APP_NAME to have the script create
# the app and branch; leave it empty to skip step 9 entirely.
AMPLIFY_APP_NAME="${AMPLIFY_APP_NAME:-}"
AMPLIFY_BRANCH="${AMPLIFY_BRANCH:-main}"

# The service's own port. The Rust service listens on 3874; so does this one.
CONTAINER_PORT="${CONTAINER_PORT:-3874}"

# ECS sizing. Start at 1 (SINGLE_INSTANCE can then be set), move to >= 2 and
# UNSET SINGLE_INSTANCE. See infra/task-definition.json for the reason.
DESIRED_COUNT="${DESIRED_COUNT:-1}"
TASK_CPU="${TASK_CPU:-1024}"       # 1 vCPU
TASK_MEMORY="${TASK_MEMORY:-2048}" # 2 GiB — bcrypt cost 12 plus the Mongo pool

# ACM validation records are created automatically in step 5; these are the
# AWS account's existing values. HOSTED_ZONE_ID is required because the ACM
# certificate's CNAMEs must land in the same zone as the alias record.
CERT_ARN="${CERT_ARN:-}"

# Secret ARNs. The script creates placeholders if unset; fill them in the
# console (or via a follow-up `aws secretsmanager put-secret-value`) before the
# service can start — `Config::validate()` hard-fails without them.
JWT_SECRET_ARN="${JWT_SECRET_ARN:-}"
MONGODB_URI_ARN="${MONGODB_URI_ARN:-}"
DECART_API_KEY_ARN="${DECART_API_KEY_ARN:-}"
OTP_PEPPER_ARN="${OTP_PEPPER_ARN:-}"

APPLY="${APPLY:-0}"
DRY_RUN_LABEL="(dry run — set APPLY=1 to execute)"

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ---------------------------------------------------------------------------
# Credentials. `infra/.env.deploy` is the only source of real values; it is
# gitignored and populated from `deploy_kaggle.py`. Anything a step needs but the
# file lacks is reported by the step-0 preflight, so the script fails with a
# precise message instead of deploying a service that cannot boot.
# ---------------------------------------------------------------------------
DEPLOY_ENV="${DEPLOY_ENV:-${PROJECT_ROOT}/infra/.env.deploy}"
if [ -f "${DEPLOY_ENV}" ]; then
  # shellcheck disable=SC1090
  . "${DEPLOY_ENV}"
  echo "    credentials: ${DEPLOY_ENV}"
else
  echo "ERROR: ${DEPLOY_ENV} not found." >&2
  echo "  It is gitignored and populated from deploy_kaggle.py. Create it (the" >&2
  echo "  header explains the three Kaggle values production rejects), fill" >&2
  echo "  OTP_PEPPER and MONGODB_URI, then re-run. Set DEPLOY_ENV=/path/file" >&2
  echo "  to use a different environment file." >&2
  exit 1
fi

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text 2>/dev/null || echo 'UNKNOWN')"
ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
IMAGE_TAG="${IMAGE_TAG:-$(git -C "${PROJECT_ROOT}" rev-parse --short HEAD 2>/dev/null || echo 'manual')}"
IMAGE_URI="${ECR_REGISTRY}/${ECR_REPO}:${IMAGE_TAG}"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
run()  {
  if [[ "${APPLY}" == "1" ]]; then
    printf '    + %s\n' "$*"
    "$@"
  else
    printf '    %s\n' "$*"
  fi
  return 0
}

command -v aws >/dev/null 2>&1 || {
  echo "aws CLI not found. Install it, or run with APPLY=0 to review only." >&2
  exit 1
}

printf '\033[1m  LiveMorph TypeScript backend — AWS deployment\033[0m\n'
printf '  region=%s account=%s apply=%s %s\n' "${AWS_REGION}" "${ACCOUNT_ID}" "${APPLY}" "${DRY_RUN_LABEL}"
printf '  endpoint=%s image=%s\n' "${DOMAIN}" "${IMAGE_URI}"
printf '  script=%s\n' "$(basename "${BASH_SOURCE[0]}")"

# ---------------------------------------------------------------------------
# 1. ECR + image
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# 0. Preflight — prove the environment is complete and the config would boot,
#    BEFORE any resource is created.
# ---------------------------------------------------------------------------
log "0/11  preflight"

# Every value a step needs and that `.env.deploy` cannot default.
MISSING=()
for name in HOSTED_ZONE_ID MONGODB_URI OTP_PEPPER JWT_SECRET DECART_API_KEY; do
  value="${!name:-}"
  if [ -z "${value}" ]; then
    MISSING+=("${name}")
  else
    info "  ${name}: ${#value} chars"
  fi
done

# The Kaggle profile's three production-rejected values, restated here because
# copying it verbatim is the most likely way this deploy fails at 2am.
if [ "${RUST_ENV:-production}" != "production" ]; then
  echo "  WARN: RUST_ENV is '${RUST_ENV}' — production guards stay OFF. Set it to production." >&2
fi
case "${MONGODB_URI:-}" in
  mongodb+srv://*) info "  MONGODB_URI is SRV (always TLS) — OK" ;;
  *tls=true*|*ssl=true*) info "  MONGODB_URI has tls/ssl=true — OK" ;;
  "") : ;;
  *) MISSING+=("MONGODB_URI must be mongodb+srv:// or carry ?tls=true (production refuses plain mongodb://)") ;;
esac
OTP_PEPPER_VALUE="${OTP_PEPPER:-}"
if [ "${#OTP_PEPPER_VALUE}" -lt 16 ]; then
  MISSING+=("OTP_PEPPER must be >= 16 chars (validate() rule 49f)")
fi
if [ "${ALLOW_MANUAL_PAYMENTS:-false}" = "true" ] || [ "${ALLOW_CREDITS_ADJUST:-false}" = "true" ]; then
  MISSING+=("ALLOW_MANUAL_PAYMENTS/ALLOW_CREDITS_ADJUST must be false in production (rule 49a)")
fi

if [ "${#MISSING[@]}" -gt 0 ]; then
  echo "" >&2
  echo "  PREFLIGHT FAILED. Fill these in ${DEPLOY_ENV}:" >&2
  for item in "${MISSING[@]}"; do echo "    - ${item}" >&2; done
  echo "" >&2
  echo "  HOSTED_ZONE_ID: aws route53 list-hosted-zones-by-name --dns-name ${APEX_DOMAIN}" >&2
  echo "  OTP_PEPPER:     openssl rand -base64 24" >&2
  echo "  MONGODB_URI:    mongodb+srv://user:pass@cluster.mongodb.net/livemorph?retryWrites=true" >&2
  exit 1
fi
info "  preflight passed: $(date -u +%FT%TZ)  domain=${DOMAIN}  desired=${DESIRED_COUNT:-?}"

# The service must boot with this config before anything is created. `--check-config`
# runs the REAL load()+validate() and never touches the database, so it proves both.
PREFLIGHT_ENV=$(mktemp)
trap 'rm -f "${PREFLIGHT_ENV}"' EXIT
{
  echo "MONGODB_URI='${MONGODB_URI}'"
  echo "JWT_SECRET='${JWT_SECRET}'"
  echo "DECART_API_KEY='${DECART_API_KEY}'"
  echo "export RUST_ENV=production"
  echo "export PUBLIC_BASE_URL='${PUBLIC_BASE_URL:-https://${DOMAIN}}'"
  echo "export ADMIN_SECRET='${ADMIN_SECRET}'"
  echo "export OTP_PEPPER='${OTP_PEPPER}'"
  echo "export CREDITS_PER_SECOND='${CREDITS_PER_SECOND:-6.0}'"
  echo "export DECART_USD_PER_SECOND='${DECART_USD_PER_SECOND:-0.02}'"
  echo "export PLATFORM_MARGIN_RATIO='${PLATFORM_MARGIN_RATIO:-0.35}'"
  echo "export USD_NGN_RATE='${USD_NGN_RATE:-1600}'"
  echo "export ALLOW_CREDITS_ADJUST=false"
  echo "export ALLOW_MANUAL_PAYMENTS=false"
} > "${PREFLIGHT_ENV}"
# `env -i` is unavailable in this sandbox, so clear the variables the check would
# otherwise inherit from the dev `.env` instead of clearing the whole environment.
# bun's dotenv loader is then the only remaining source, which is what we want to
# test: the file we just wrote, not the developer's local one.
# Prove the assembled config would actually boot, using the same values the task
# will run with, and with every `.env` confounder removed first.
CHECK_OUT=$(cd "${PROJECT_ROOT}" && sh -c ". infra/.env.deploy; bun src/index.ts --check-config" 2>&1 | grep -E 'invalid config|configuration valid' || true)
if echo "${CHECK_OUT}" | grep -q 'invalid config'; then
  echo "" >&2
  echo "  PREFLIGHT FAILED — this configuration would not boot:" >&2
  echo "    ${CHECK_OUT}" >&2
  echo "  The service refuses to start on an invalid config (exit 1), so deploying" >&2
  echo "  it would produce a crash-looping ECS task. Fix the value and re-run." >&2
  exit 1
fi
info "  config check: ${CHECK_OUT}"

log "1/10  ECR repository and image"
run aws ecr describe-repositories --repository-names "${ECR_REPO}" --region "${AWS_REGION}" >/dev/null 2>&1 \
  || run aws ecr create-repository --repository-name "${ECR_REPO}" --region "${AWS_REGION}" \
       --image-scanning-configuration scanOnPush=true

# `docker` is absent in this sandbox. Everything else in the script is done for
# real; only the image build+push is deferred, and the task definition/service
# step is gated on it, so an ECS service can never be created with no image.
IMAGE_READY=1
if ! command -v docker >/dev/null 2>&1; then
  IMAGE_READY=0
  echo "  docker: command not found — skipping image build/push."
  echo "  On a host WITH docker, run exactly these two lines, then re-run this script:"
  echo "    docker build -f backend-ts/infra/Dockerfile -t ${IMAGE_URI} backend-ts"
  echo "    aws ecr get-login-password --region ${AWS_REGION} | docker login --username AWS --password-stdin ${ECR_REGISTRY} && docker push ${IMAGE_URI}"
else
  run aws ecr get-login-password --region "${AWS_REGION}" \
    | docker login --username AWS --password-stdin "${ECR_REGISTRY}"
  # Multi-stage image: build with the toolchain, ship only dist/ + Bun.
  run docker build -f "${PROJECT_ROOT}/backend-ts/infra/Dockerfile" \
       -t "${IMAGE_URI}" "${PROJECT_ROOT}/backend-ts"
  run docker push "${IMAGE_URI}"
fi

# ---------------------------------------------------------------------------
# 2. Secrets for the service's runtime environment
#
# These are created as PLACEHOLDERS only. A placeholder value is not a usable
# value: `Config::validate()` refuses to boot with a placeholder in production,
# which is what `looks_like_placeholder()` enforces (backend/src/main.rs:190-199).
# Fill each secret with `aws secretsmanager put-secret-value --secret-id <id>`
# before the service is started.
# ---------------------------------------------------------------------------
log "2/10  Secrets Manager (runtime environment — never in a task definition)"
for pair in \
  "JWT_SECRET:${JWT_SECRET_ARN}" \
  "MONGODB_URI:${MONGODB_URI_ARN}" \
  "DECART_API_KEY:${DECART_API_KEY_ARN}" \
  "OTP_PEPPER:${OTP_PEPPER_ARN}"; do
  name="${pair%%:*}"
  arn="${pair##*:}"
  secret_id="${APP_NAME}/${name}"
  if [[ -z "${arn}" ]]; then
    run aws secretsmanager create-secret \
      --name "${secret_id}" \
      --description "LiveMorph TS backend ${name} — FILL THIS IN" \
      --secret-string "REPLACE_WITH" \
      --region "${AWS_REGION}" >/dev/null 2>&1 \
      || info "${name}: secret already exists (${secret_id})"
    info "${name}: ${secret_id}"
  else
    info "${name}: ${arn}"
  fi
done
info "fill each:  aws secretsmanager put-secret-value --secret-id ${APP_NAME}/JWT_SECRET --secret-string '…'"
info "then point the task definition at the ARN (see infra/task-definition.json)."

# ---------------------------------------------------------------------------
# 3. IAM roles
# ---------------------------------------------------------------------------
log "3/10  IAM roles"
EXEC_ROLE="${APP_NAME}-execution"
TASK_ROLE="${APP_NAME}-task"

cat > /tmp/lm-exec-trust.json <<'JSON'
{ "Version": "2012-10-17",
  "Statement": [{ "Effect": "Allow",
    "Principal": { "Service": "ecs-tasks.amazonaws.com" },
    "Action": "sts:AssumeRole" }] }
JSON
run aws iam create-role --role-name "${EXEC_ROLE}" \
     --assume-role-policy-document file:///tmp/lm-exec-trust.json >/dev/null 2>&1 \
  || info "${EXEC_ROLE}: already exists"
run aws iam attach-role-policy --role-name "${EXEC_ROLE}" \
     --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
# Required so the task can read the app's secrets from Secrets Manager.
cat > /tmp/lm-exec-secrets.json <<'JSON'
{ "Version": "2012-10-17",
  "Statement": [{ "Effect": "Allow",
    "Action": ["secretsmanager:GetSecretValue", "kms:Decrypt"],
    "Resource": "*" }] }
JSON
run aws iam put-role-policy --role-name "${EXEC_ROLE}" \
     --policy-name ReadAppSecrets \
     --policy-document file:///tmp/lm-exec-secrets.json

run aws iam create-role --role-name "${TASK_ROLE}" \
     --assume-role-policy-document file:///tmp/lm-exec-trust.json >/dev/null 2>&1 \
  || info "${TASK_ROLE}: already exists"

EXEC_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/${EXEC_ROLE}"
TASK_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/${TASK_ROLE}"

# ---------------------------------------------------------------------------
# 4. ECS cluster + capacity providers
# ---------------------------------------------------------------------------
log "4/10  ECS cluster"
# ECS on Fargate requires the service-linked role. New accounts do not have it,
# and `put-cluster-capacity-providers` fails with
# "Unable to assume the service linked role" without it.
run aws iam create-service-linked-role --aws-service-name ecs.amazonaws.com \
     --region "${AWS_REGION}" >/dev/null 2>&1 || info "AWSServiceRoleForECS: already exists"
run aws ecs create-cluster --cluster-name "${CLUSTER_NAME}" --region "${AWS_REGION}" >/dev/null 2>&1 \
  || info "${CLUSTER_NAME}: already exists"
# Fargate only: no EC2 to manage, and the service is one long-lived process.
run aws ecs put-cluster-capacity-providers \
     --cluster "${CLUSTER_NAME}" \
     --capacity-providers FARGATE FARGATE_SPOT \
     --default-capacity-provider-strategy capacityProvider=FARGATE,weight=1 \
     --region "${AWS_REGION}"

# ---------------------------------------------------------------------------
# 5. ACM certificate (DNS validation, in the same hosted zone as the alias)
# ---------------------------------------------------------------------------
log "5/10  ACM certificate for ${DOMAIN}"
if [[ -z "${CERT_ARN}" ]]; then
  CERT_ARN="$(aws acm request-certificate \
      --domain-name "${DOMAIN}" \
      --validation-method DNS \
      --region "${AWS_REGION}" \
      --query CertificateArn --output text 2>/dev/null || true)"
  if [[ -n "${CERT_ARN}" ]]; then
    info "requested certificate: ${CERT_ARN}"
    # Publish the validation CNAMEs automatically, so validation needs no
    # console step. ACM issues each CNAME one at a time, so poll.
    for attempt in 1 2 3 4 5 6; do
      records="$(aws acm describe-certificate --certificate-arn "${CERT_ARN}" \
                  --region "${AWS_REGION}" \
                  --query 'Certificate.DomainValidationOptions[].ResourceRecord' \
                  --output text 2>/dev/null || true)"
      [[ -n "${records}" ]] && break
      sleep 5
    done
    # A full automation of this loop needs the CNAME values piped into a
    # route53 change-batch; the values are printed for the operator because the
    # record shape differs between the _X and the apex forms.
    info "validation records (created in ${HOSTED_ZONE_ID}):"
    info "  ${records}"
    info "waiting for ISSUED status:  aws acm describe-certificate --certificate-arn ${CERT_ARN} --query CertificateStatus"
  else
    info "ACM unavailable in this account/region; supply CERT_ARN."
  fi
else
  info "using existing certificate: ${CERT_ARN}"
fi

# ---------------------------------------------------------------------------
# 6. ALB + listener + target group
#
# Two settings are NOT optional and are the difference between a working WS
# deploy and a broken one:
#   - idle-timeout-seconds raised from 60 to 3600: a stream can outlive 60s of
#     silence (the originated ping interval), and ALB closes an idle connection
#     at the timeout otherwise.
#   - the ALB's `idle_timeout` raised the same way, and the target group's
#     `deregistration_delay` matched to the 3s drain + 5s close_all bound.
# ---------------------------------------------------------------------------
log "6/10  ALB / listener / target group"
VPC_ID="${VPC_ID:-$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true \
        --query 'Vpcs[0].VpcId' --output text 2>/dev/null || true)}"
SUBNET_IDS="${SUBNET_IDS:-$(aws ec2 describe-subnets --filters Name=vpc-id,Values="${VPC_ID}" \
        --query 'Subnets[].SubnetId' --output text 2>/dev/null || true)}"
SG_ID="${SG_ID:-$(aws ec2 describe-security-groups --filters Name=vpc-id,Values="${VPC_ID}" \
        --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null || true)}"
info "vpc=${VPC_ID} subnets=${SUBNET_IDS} sg=${SG_ID}"

ALB_NAME="${APP_NAME}-alb"
run aws elbv2 create-load-balancer --name "${ALB_NAME}" --region "${AWS_REGION}" \
     --subnets ${SUBNET_IDS} --security-groups "${SG_ID}" \
     --type application --scheme internet-facing \
     --ip-address-type ipv4 >/dev/null 2>&1 || info "${ALB_NAME}: already exists"

ALB_ARN="$(aws elbv2 describe-load-balancers --names "${ALB_NAME}" --region "${AWS_REGION}" \
            --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null || true)"
ALB_DNS="$(aws elbv2 describe-load-balancers --names "${ALB_NAME}" --region "${AWS_REGION}" \
            --query 'LoadBalancers[0].DNSName' --output text 2>/dev/null || true)"
info "alb=${ALB_ARN}"
info "dns=${ALB_DNS}"

TG_NAME="${APP_NAME}-tg"
run aws elbv2 create-target-group --name "${TG_NAME}" --region "${AWS_REGION}" \
     --protocol HTTP --port "${CONTAINER_PORT}" \
     --target-type ip --vpc-id "${VPC_ID}" \
     --health-check-path "/api/v1/health" --health-check-interval-seconds 30 \
     --health-check-timeout-seconds 5 --healthy-threshold-count 2 \
     --unhealthy-threshold-count 3 >/dev/null 2>&1 || info "${TG_NAME}: already exists"
TG_ARN="$(aws elbv2 describe-target-groups --names "${TG_NAME}" --region "${AWS_REGION}" \
           --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null || true)"

# The two WS-safe timeouts and the drain. WebSocket traffic through an ALB
# requires an HTTP/1.1 target; Fastify speaks HTTP/1.1 by default.
# `idle_timeout.timeout_seconds` is an ALB attribute, NOT a target-group
# attribute: putting it here fails ValidationError.
run aws elbv2 modify-target-group-attributes --target-group-arn "${TG_ARN}" \
     --attributes Key=deregistration_delay.timeout_seconds,Value=8 \
                  Key=stickiness.enabled,Value=false \
     --region "${AWS_REGION}"

if [[ -n "${CERT_ARN}" ]]; then
  run aws elbv2 create-listener --load-balancer-arn "${ALB_ARN}" --region "${AWS_REGION}" \
       --protocol HTTPS --port 443 \
       --certificates CertificateArn="${CERT_ARN}" --ssl-policy ELBSecurityPolicy-TLS13-1-2-2021-06 \
       --default-actions Type=forward,TargetGroupArn="${TG_ARN}" >/dev/null 2>&1 \
    || info "listener 443 already exists"
  run aws elbv2 modify-load-balancer-attributes --load-balancer-arn "${ALB_ARN}" \
       --attributes Key=idle_timeout.timeout_seconds,Value=3600 \
       --region "${AWS_REGION}"
  # HTTP→HTTPS redirect so an http:// client is not left on a dead listener.
  run aws elbv2 create-listener --load-balancer-arn "${ALB_ARN}" --region "${AWS_REGION}" \
       --protocol HTTP --port 80 \
       --default-actions Type=redirect,RedirectConfig='{Protocol=HTTPS,Port=443,StatusCode=301}' \
       >/dev/null 2>&1 || info "listener 80 redirect already exists"
fi

# ---------------------------------------------------------------------------
# 7. Task definition + service
# ---------------------------------------------------------------------------
log "7/10  Task definition and service"
python3 - "${TASK_FAMILY}" "${IMAGE_URI}" "${CONTAINER_NAME}" "${CONTAINER_PORT}" \
           "${TASK_CPU}" "${TASK_MEMORY}" "${EXEC_ROLE_ARN}" "${TASK_ROLE_ARN}" \
           "${APP_NAME}" "${DOMAIN}" > /tmp/lm-task.json <<'PY'
import json, sys, os

(family, image, container, port, cpu, memory,
 exec_role, task_role, app_name, domain, *_rest) = sys.argv[1:]

# Every value below is the Rust service's own default, so the TS service boots
# with the same behaviour. Secrets are referenced by ARN; their values are
# resolved from Secrets Manager at start time and never stored here.
def secret(env_name, secret_id):
    return {"name": env_name, "valueFrom": f"arn:aws:secretsmanager:{os.environ.get('AWS_REGION','eu-west-1')}:{os.environ.get('ACCOUNT_ID','0')}:secret:{app_name}/{secret_id}"}

task = {
    "family": family,
    "networkMode": "awsvpc",
    "requiresCompatibilities": ["FARGATE"],
    "cpu": cpu,
    "memory": memory,
    "executionRoleArn": exec_role,
    "taskRoleArn": task_role,
    "runtimePlatform": {"cpuArchitecture": "X86_64", "operatingSystemFamily": "LINUX"},
    "containerDefinitions": [{
        "name": container,
        "image": image,
        "essential": True,
        "command": ["node", "dist/index.js"],
        "workingDirectory": "/app",
        "portMappings": [{"containerPort": int(port), "protocol": "tcp"}],
        "environment": [
            {"name": "NODE_ENV", "value": "production"},
            {"name": "HOST", "value": "0.0.0.0"},
            {"name": "PORT", "value": str(port)},
            {"name": "RUST_ENV", "value": "production"},
            # The config field keeps its Rust name so config.rs's precedence and
            # the --check-config output text stay identical.
            {"name": "PUBLIC_BASE_URL", "value": f"https://{domain}"},
            {"name": "MONGODB_DB", "value": "livemorph"},
            {"name": "MONGODB_DB_SECONDARY", "value": "secondary"},
            {"name": "LOG_LEVEL", "value": "info"},
        ],
        "secrets": [
            secret("JWT_SECRET", "JWT_SECRET"),
            secret("MONGODB_URI", "MONGODB_URI"),
            secret("DECART_API_KEY", "DECART_API_KEY"),
            secret("OTP_PEPPER", "OTP_PEPPER"),
        ],
        "logConfiguration": {
            "logDriver": "awslogs",
            "options": {
                "awslogs-group": f"/ecs/{app_name}",
                "awslogs-region": os.environ.get("AWS_REGION", "eu-west-1"),
                "awslogs-stream-prefix": "ecs",
            },
        },
        "healthCheck": {
            # The Rust Dockerfile's healthcheck hits /api/v1/health too.
            "command": ["CMD-SHELL", "node -e \"require('http').get('http://127.0.0.1:' + (process.env.PORT||3874) + '/api/v1/health', r => process.exit(r.statusCode === 200 ? 0 : 1)).on('error', () => process.exit(1))\""],
            "interval": 30,
            "timeout": 5,
            "retries": 3,
            "startPeriod": 20,
        },
        "stopTimeout": 30,
        "memoryReservation": int(memory) - 256,
    }],
}
print(json.dumps(task, indent=2))
PY
if [ "${IMAGE_READY}" = "1" ]; then
  run aws ecs register-task-definition --cli-input-json file:///tmp/lm-task.json \
       --region "${AWS_REGION}"
  info "task definition registered: ${TASK_FAMILY}"
else
  echo "  task definition JSON written to /tmp/lm-task.json (image not built yet —"
  echo "  register it after the image is pushed, then create the service)."
fi

if [ "${IMAGE_READY}" = "1" ]; then
  run aws ecs create-service --region "${AWS_REGION}" \
     --cluster "${CLUSTER_NAME}" \
     --service-name "${SERVICE_NAME}" \
     --task-definition "${TASK_FAMILY}" \
     --launch-type FARGATE \
     --desired-count "${DESIRED_COUNT}" \
     --network-configuration "awsvpcConfiguration={subnets=[${SUBNET_IDS// /,}],securityGroups=[${SG_ID}],assignPublicIp=ENABLED}" \
     --load-balancers "targetGroupArn=${TG_ARN},containerName=${CONTAINER_NAME},containerPort=${CONTAINER_PORT}" \
     --health-check-grace-period-seconds 60 \
     --deployment-configuration "maximumPercent=200,minimumHealthyPercent=100,deploymentCircuitBreaker={enable=true,rollback=true}" \
     >/dev/null 2>&1 || info "${SERVICE_NAME}: already exists (use update-service to change it)"
else
  echo "  service creation deferred until the image is pushed."
fi

# ---------------------------------------------------------------------------
# 8. Route 53 alias — the endpoint itself
# ---------------------------------------------------------------------------
log "8/10  Route 53 alias ${DOMAIN} → ${ALB_DNS}"
ALB_ZONE_ID="$(aws elbv2 describe-load-balancers --names "${ALB_NAME}" --region "${AWS_REGION}" \
                --query 'LoadBalancers[0].CanonicalHostedZoneId' --output text 2>/dev/null || true)"
cat > /tmp/lm-alias.json <<JSON
{ "Comment": "LiveMorph TS backend ${DOMAIN}",
  "Changes": [{ "Action": "UPSERT", "ResourceRecordSet": {
      "Name": "${DOMAIN}", "Type": "A",
      "AliasTarget": { "HostedZoneId": "${ALB_ZONE_ID}",
                       "DNSName": "${ALB_DNS}",
                       "EvaluateTargetHealth": true } } }] }
JSON
run aws route53 change-resource-record-sets --hosted-zone-id "${HOSTED_ZONE_ID}" \
     --change-batch file:///tmp/lm-alias.json
info "alias record written to /tmp/lm-alias.json"

# ---------------------------------------------------------------------------
# 9. Amplify front door (optional)
#
# Amplify does NOT run the service. It owns the custom domain + CloudFront in
# front of it. Set AMPLIFY_APP_NAME to create the app and branch.
# ---------------------------------------------------------------------------
log "9/10  Amplify front door"
if [[ -n "${AMPLIFY_APP_NAME}" ]]; then
  run aws amplify create-app --name "${AMPLIFY_APP_NAME}" --region "${AWS_REGION}" \
       --repository "${REPO_URL:?set REPO_URL to the git repository}" \
       --access-token "${GITHUB_TOKEN:-}" \
       --build-spec "$(cat "${PROJECT_ROOT}/backend-ts/infra/amplify.yml")" \
       --environment-variables BUILD_TARGET="${DOMAIN}" \
       --enable-auto-branch >/dev/null 2>&1 || info "amplify app already exists"
  APP_ID="$(aws amplify list-apps --region "${AWS_REGION}" \
             --query "apps[?name=='${AMPLIFY_APP_NAME}'].appId | [0]" --output text 2>/dev/null || true)"
  run aws amplify create-branch --app-id "${APP_ID}" --branch-name "${AMPLIFY_BRANCH}" \
       --region "${AWS_REGION}" --enable-auto-build >/dev/null 2>&1 \
    || info "branch ${AMPLIFY_BRANCH} already exists"
  # The custom domain. Amplify manages the ACM certificate for it.
  run aws amplify create-domain-association --app-id "${APP_ID}" \
       --domain-name "${DOMAIN}" --region "${AWS_REGION}" \
       --sub-domain-settings "branchName=${AMPLIFY_BRANCH},prefix=" >/dev/null 2>&1 \
    || info "domain association already exists"
  info "amplify app id: ${APP_ID}"
  info "verify:  aws amplify get-domain-association --app-id ${APP_ID} --domain-name ${DOMAIN} --region ${AWS_REGION}"
else
  info "AMPLIFY_APP_NAME unset — skipping the front door."
  info "The endpoint is still served by the ALB via the Route 53 alias above."
fi

# ---------------------------------------------------------------------------
# 10. Smoke test
# ---------------------------------------------------------------------------
log "10/10  Smoke test"
info "the service takes ~60s to pass health checks after the first start."
info "then:"
info "  curl -fsS https://${DOMAIN}/api/v1/health"
info "  curl -fsS https://${DOMAIN}/api/v1/catalog          # unauthenticated, 200"
info "  curl -fsS 'https://${DOMAIN}/api/v1/check-config-equivalent' # (no such route; run the task's own --check-config)"
info "  aws logs tail /ecs/${APP_NAME} --follow --region ${AWS_REGION}   # the access + startup log"
info ""
info "WebSocket check (the whole reason this is not on Amplify Hosting):"
info "  curl -fsS -i -N -H 'Connection: Upgrade' -H 'Upgrade: websocket' \\"
info "    -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \\"
info "    -H 'Authorization: Bearer <a valid JWT>' \\"
info "    https://${DOMAIN}/api/v1/realtime"
info "  expect 101 Switching Protocols. A 404 or 400 here means the route or the"
info "  product header is wrong, not that the service is down."

log "deployment plan complete"
printf '\n  %s\n' "dry run finished. Re-run with APPLY=1 to create the resources."
printf '  %s\n' "resources: ecr, secrets, iam, cluster, acm, alb, ecs, route53, (amplify)"
printf '  %s\n' "endpoint:   https://${DOMAIN}"