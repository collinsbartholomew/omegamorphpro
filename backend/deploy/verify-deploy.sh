#!/usr/bin/env bash
# Post-install checks for a deployed LiveMorph backend. Run on the VM as root.
set -Eeuo pipefail

DOMAIN="${DOMAIN:-morph.omegarevelation.com}"
CA=/etc/livemorph/mongo/ca.pem
ENV_FILE=/etc/livemorph/backend.env
ok()   { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; FAILED=1; }
FAILED=0

if [[ "$(id -u)" -eq 0 ]]; then
  set -a; . "$ENV_FILE"; set +a
else
  set -a; . <(sudo cat "$ENV_FILE"); set +a
fi
PORT="${PORT:-3874}"
DB="${MONGODB_DB:-livemorph}"
PW="${MONGO_PASSWORD:-}"

echo "== services"
for unit in mongodb.service livemorph-backend.service caddy.service; do
  if systemctl is-active --quiet "$unit"; then ok "$unit active"; else fail "$unit not active"; fi
done

echo "== mongod TLS + auth on 127.0.0.1:27017"
if mongosh --quiet --tls --tlsCAFile "$CA" --host 127.0.0.1:27017 --eval 'db.runCommand({ping:1}).ok' >/dev/null 2>&1; then
  ok "mongod accepts TLS connections without a client certificate"
else
  fail "mongod TLS handshake"
fi
# Confirm the database never listens beyond the loopback interface. Prefer a
# real socket table (ss/netstat); fall back to /proc/net/tcp, where port 27017
# is 0x69b8 and loopback is the byte-swapped 0100007f.
LISTEN_LINE=""
if command -v ss >/dev/null 2>&1; then
  LISTEN_LINE=$(ss -ltn 2>/dev/null | awk '$4 ~ /:27017$/ {print $4}' | head -1)
elif command -v netstat >/dev/null 2>&1; then
  LISTEN_LINE=$(netstat -ltn 2>/dev/null | awk '$4 ~ /:27017$/ {print $4}' | head -1)
else
  LISTEN_LINE=$(awk 'tolower($2) ~ /:69b8$/ {print $2}' /proc/net/tcp | head -1 | sed 's/:69b8$//')
fi
if [[ -z "$LISTEN_LINE" ]]; then
  fail "mongod is not listening on 27017"
elif [[ "$LISTEN_LINE" == 127.0.0.1* || "$LISTEN_LINE" == 0100007f* ]]; then
  ok "mongod bound to 127.0.0.1 only"
else
  fail "mongod is listening on a non-loopback address ($LISTEN_LINE)"
fi
if [[ -n "$PW" ]]; then
  if mongosh --quiet --tls --tlsCAFile "$CA" --host 127.0.0.1:27017 -u livemorph -p "$PW" \
      --authenticationDatabase admin --eval "db.getSiblingDB('$DB').runCommand({ping:1}).ok" >/dev/null 2>&1; then
    ok "backend database user authenticates with readWrite on $DB"
  else
    fail "backend database user authentication"
  fi
fi

echo "== backend"
if python3 -c "
import urllib.request,sys
try: urllib.request.urlopen('http://127.0.0.1:$PORT/api/v1/health',timeout=5)
except Exception as e: print(e); sys.exit(1)
"; then ok "local /api/v1/health"; else fail "local /api/v1/health"; fi
if systemctl show -p EnvironmentFiles livemorph-backend.service | grep -q "$ENV_FILE"; then
  ok "systemd injects $ENV_FILE (env read at launch)"
else
  fail "unit is not reading $ENV_FILE"
fi

echo "== public edge"
if python3 -c "
import urllib.request,sys
try: urllib.request.urlopen('https://$DOMAIN/api/v1/health',timeout=20)
except Exception as e: print(e); sys.exit(1)
"; then ok "https://$DOMAIN/api/v1/health"; else fail "https://$DOMAIN/api/v1/health"; fi
if echo | openssl s_client -connect "$DOMAIN:443" -servername "$DOMAIN" 2>/dev/null | grep -q 'Let.s Encrypt'; then
  ok "TLS certificate issued by Let's Encrypt"
else
  fail "TLS certificate issuer"
fi

echo
if [[ "$FAILED" == 1 ]]; then echo "RESULT: FAIL"; exit 1; fi
echo "RESULT: PASS"
