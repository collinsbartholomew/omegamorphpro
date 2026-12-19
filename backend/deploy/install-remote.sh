#!/usr/bin/env bash
# LiveMorph backend installer for the Oracle Cloud VM.
# Arch Linux, glibc 2.44, 1 GB RAM. No Docker. Run as 'ubuntu' (passwordless sudo).
set -Eeuo pipefail

DOMAIN="${DOMAIN:-morph.omegarevelation.com}"
APP_DIR=/opt/livemorph-backend
ETC_DIR=/etc/livemorph
CA_DIR="$ETC_DIR/mongo"
MONGO_CA="$CA_DIR/ca.pem"
MONGO_SERVER_PEM="$CA_DIR/server.pem"
ENV_FILE="$ETC_DIR/backend.env"
MONGO_CONF=/etc/mongodb.conf
SRC_ENV="${1:-}"
BINARY="${2:-/tmp/livemorph-backend}"

log() { printf '\n=== %s\n' "$*"; }

if [[ -z "$SRC_ENV" || ! -f "$SRC_ENV" ]]; then
    echo "usage: bash install-remote.sh <path/to/backend.env> [binary]" >&2
    exit 2
fi
if [[ ! -f "$BINARY" ]]; then
    echo "backend binary not found at $BINARY" >&2
    exit 2
fi

# ── part 1: packages, accounts, layout, binary ─────────────────
log "install packages"
sudo pacman -Sy --noconfirm >/dev/null
sudo pacman -S --needed --noconfirm caddy >/dev/null
command -v mongod >/dev/null || { echo "mongod not installed" >&2; exit 2; }
command -v mongosh >/dev/null || { echo "mongosh not installed" >&2; exit 2; }

log "create the service account and directories"
id -u livemorph >/dev/null 2>&1 || sudo useradd --system --home "$APP_DIR" --shell /usr/bin/nologin livemorph
sudo install -d -o livemorph -g livemorph -m 0750 "$APP_DIR" "$APP_DIR/current"
sudo install -o root -g livemorph -m 0750 "$BINARY" "$APP_DIR/current/livemorph-backend"
# The CA directory must be world-traversable: mongod (mongodb user) reads the
# server certificate, the backend (livemorph user) reads the CA.
sudo install -d -o root -g root -m 0755 "$ETC_DIR" "$CA_DIR"
sudo install -d -o mongodb -g mongodb -m 0700 /var/lib/mongodb /var/log/mongodb

# ── part 2: MongoDB TLS material (loopback self-signed CA) ─────
log "mint the MongoDB TLS material"
if [[ ! -f "$MONGO_CA" ]]; then
    TMP=$(mktemp -d)
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "$TMP/ca.key" -out "$TMP/ca.pem" \
        -subj "/CN=LiveMorph Local Mongo CA" >/dev/null 2>&1
    openssl req -newkey rsa:2048 -nodes -keyout "$TMP/server.key" -out "$TMP/server.csr" \
        -subj "/CN=localhost" >/dev/null 2>&1
    printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\n' > "$TMP/server.ext"
    openssl x509 -req -in "$TMP/server.csr" -CA "$TMP/ca.pem" -CAkey "$TMP/ca.key" \
        -CAcreateserial -days 3650 -out "$TMP/server.crt" -extfile "$TMP/server.ext" >/dev/null 2>&1
    cat "$TMP/server.key" "$TMP/server.crt" > "$TMP/server.pem"
    sudo install -o mongodb -g mongodb -m 0600 "$TMP/server.pem" "$MONGO_SERVER_PEM"
    sudo install -o root -g root -m 0644 "$TMP/ca.pem" "$MONGO_CA"
    rm -rf "$TMP"
fi

# ── part 3: mongod config + start ─────────────────────────────
log "write the mongod config (TLS required, auth, loopback only)"
sudo tee "$MONGO_CONF" >/dev/null <<EOF
storage:
  dbPath: /var/lib/mongodb
  engine: wiredTiger
  wiredTiger:
    engineConfig:
      cacheSizeGB: 0.25
systemLog:
  destination: file
  logAppend: true
  path: /var/log/mongodb/mongod.log
net:
  port: 27017
  bindIp: 127.0.0.1
  tls:
    mode: requireTLS
    certificateKeyFile: $MONGO_SERVER_PEM
    CAFile: $MONGO_CA
    allowConnectionsWithoutCertificates: true
processManagement:
  timeZoneInfo: /usr/share/zoneinfo
EOF
sudo chown -R mongodb:mongodb /var/lib/mongodb /var/log/mongodb
sudo systemctl daemon-reload
sudo systemctl enable --now mongodb.service

MONGO_TLS_ARGS="--tls --tlsCAFile $MONGO_CA --host 127.0.0.1:27017"

wait_mongod_tls() {
    for _ in $(seq 1 90); do
        if mongosh --quiet $MONGO_TLS_ARGS --eval 'db.runCommand({ping:1}).ok' >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    return 1
}

log "wait for mongod to accept TLS connections"
wait_mongod_tls || { echo "mongod never came up" >&2; sudo journalctl -u mongodb.service -n 40 --no-pager >&2; exit 1; }

# ── part 4: env file + application database user ──────────────
log "install the backend environment file"
sudo install -o root -g livemorph -m 0640 "$SRC_ENV" "$ENV_FILE"
# The env file is root:livemorph 0640, so read it through sudo rather than
# sourcing it directly (this script may run as an unprivileged sudoer).
set -a; . <(sudo cat "$ENV_FILE"); set +a
DB_NAME="${MONGODB_DB:-livemorph}"
DB_SECONDARY="${MONGODB_DB_SECONDARY:-secondary}"

log "bootstrap the application database user"
if [[ -n "${MONGO_PASSWORD:-}" ]]; then
    if ! mongosh $MONGO_TLS_ARGS --quiet -u livemorph -p "$MONGO_PASSWORD" --authenticationDatabase admin \
        --eval 'db.runCommand({ping:1}).ok' >/dev/null 2>&1; then
        # Phase 1: drop authorization so the first user can be created directly.
        sudo sed -i '/^security:/,$d' "$MONGO_CONF"
        sudo systemctl restart mongodb.service
        wait_mongod_tls || { echo "mongod would not restart for bootstrap" >&2; exit 1; }
        mongosh $MONGO_TLS_ARGS --quiet --eval "
            db.getSiblingDB('admin').createUser({
                user: 'livemorph',
                pwd: '${MONGO_PASSWORD}',
                roles: [{role:'readWrite', db:'${DB_NAME}'}, {role:'readWrite', db:'${DB_SECONDARY}'}]
            })"
        echo "database user created"
    else
        echo "database user already exists"
    fi
    # Phase 2 (always): authorization on, then confirm the credentials work.
    printf 'security:\n  authorization: enabled\n' | sudo tee -a "$MONGO_CONF" >/dev/null
    sudo systemctl restart mongodb.service
    wait_mongod_tls || { echo "mongod would not restart with authorization" >&2; exit 1; }
    mongosh $MONGO_TLS_ARGS --quiet -u livemorph -p "$MONGO_PASSWORD" --authenticationDatabase admin \
        --eval 'db.runCommand({ping:1}).ok' >/dev/null 2>&1 \
        || { echo "database credentials do not authenticate" >&2; exit 1; }
    echo "authorization enabled and credentials verified"
fi

# ── part 5: systemd unit ───────────────────────────────────
log "install the backend systemd unit"
sudo tee /etc/systemd/system/livemorph-backend.service >/dev/null <<EOF
[Unit]
Description=LiveMorph Rust backend
After=network-online.target mongodb.service caddy.service
Wants=network-online.target mongodb.service

[Service]
Type=simple
User=livemorph
Group=livemorph
EnvironmentFile=$ENV_FILE
WorkingDirectory=$APP_DIR/current
ExecStart=$APP_DIR/current/livemorph-backend
Restart=always
RestartSec=3
TimeoutStopSec=30
LimitNOFILE=65536
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ReadWritePaths=$APP_DIR

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload

# ── part 6: Caddy TLS termination ──────────────────────────
log "install the Caddy site"
sudo install -d -o root -g root -m 0755 /etc/caddy
sudo tee /etc/caddy/Caddyfile >/dev/null <<EOF
$DOMAIN {
    encode zstd gzip
    reverse_proxy 127.0.0.1:${PORT:-3874} {
        header_up Host {host}
        header_up X-Forwarded-For {remote_host}
        header_up X-Forwarded-Proto {scheme}
    }
}
EOF
sudo systemctl enable --now caddy.service

# ── part 7: start the backend and verify ───────────────────
log "start the backend"
sudo systemctl enable --now livemorph-backend.service
sudo systemctl restart livemorph-backend.service

log "wait for the local health endpoint"
LOCAL_HEALTHY=0
for _ in $(seq 1 60); do
    if python3 -c "
import urllib.request,sys
try:
    urllib.request.urlopen('http://127.0.0.1:${PORT:-3874}/api/v1/health', timeout=2)
except Exception:
    sys.exit(1)
"; then
        LOCAL_HEALTHY=1
        break
    fi
    sleep 1
done
if [[ "$LOCAL_HEALTHY" != 1 ]]; then
    echo "backend failed the local health check; recent logs:" >&2
    sudo journalctl -u livemorph-backend -n 60 --no-pager >&2
    exit 1
fi

log "done"
echo "local health:    http://127.0.0.1:${PORT:-3874}/api/v1/health"
echo "public endpoint: https://$DOMAIN/api/v1/health"
echo "env file:        $ENV_FILE (root:livemorph 0640)"
echo "backend binary:  $APP_DIR/current/livemorph-backend"
echo "database:        mongod on 127.0.0.1:27017, TLS required, user 'livemorph'"
