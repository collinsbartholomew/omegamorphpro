#!/usr/bin/env bash
# Move the LiveMorph backend configuration to a user-owned env file that
# ~/.bashrc sources, install the restart script and the update+config agent.
# Run on the VM as 'ubuntu' (passwordless sudo). Idempotent.
set -Eeuo pipefail

SERVICE=livemorph-backend
USER_NAME="${SUDO_USER:-$USER}"
HOME_DIR=$(getent passwd "$USER_NAME" | cut -d: -f6)
ENV_FILE="$HOME_DIR/.livemorph-backend.env"
PREFIX=/opt/livemorph-backend
OLD_ENV=/etc/livemorph/backend.env
UNIT=/etc/systemd/system/$SERVICE.service
DEPLOY_DIR="$(cd "$(dirname "$0")" && pwd)"

log() { printf '\n=== %s\n' "$*"; }

# 1 - relocate the env file to the user's home
log "relocating the env file to $ENV_FILE"
if [ -f "$OLD_ENV" ] && [ ! -f "$ENV_FILE" ]; then
    sudo cp "$OLD_ENV" "$ENV_FILE"
fi
if [ ! -f "$ENV_FILE" ]; then
    echo "no env file found at $ENV_FILE or $OLD_ENV" >&2
    exit 2
fi
sudo chown "$USER_NAME:$USER_NAME" "$ENV_FILE"
chmod 600 "$ENV_FILE"
echo "env file: $ENV_FILE (owner $USER_NAME, mode 600 - edit it freely)"

# 2 - source it from ~/.bashrc
log "wiring ~/.bashrc"
BASHRC="$HOME_DIR/.bashrc"
touch "$BASHRC"
MARK='# >>> livemorph-backend env >>>'
if grep -qF "$MARK" "$BASHRC"; then
    echo "env block already present in $BASHRC"
else
    cat >> "$BASHRC" <<EOF

$MARK
# LiveMorph backend configuration. Edit ~/.livemorph-backend.env to change
# any value, then run: livemorph-restart
if [ -f "$ENV_FILE" ]; then
    set -a
    . "$ENV_FILE"
    set +a
fi
# <<< livemorph-backend env <<<
EOF
    echo "added an env block to $BASHRC"
fi

# 3 - point systemd at the user-owned env file
log "pointing the systemd unit at the env file"
sudo sed -i "s|^EnvironmentFile=.*|EnvironmentFile=$ENV_FILE|" "$UNIT"
grep -n 'EnvironmentFile' "$UNIT"
sudo systemctl daemon-reload

# 4 - restart script
log "installing livemorph-restart"
sudo install -o root -g root -m 0755 \
    "$DEPLOY_DIR/livemorph-restart" /usr/local/bin/livemorph-restart
echo "installed: /usr/local/bin/livemorph-restart"

# 5 - update + config agent
log "installing the update and config agent"
sudo install -d -o root -g root -m 0755 "$PREFIX"
sudo install -o root -g root -m 0755 \
    "$DEPLOY_DIR/update-agent.sh" "$PREFIX/update-agent.sh"
sudo install -o root -g root -m 0644 \
    "$DEPLOY_DIR/livemorph-updater.service" /etc/systemd/system/
sudo install -o root -g root -m 0644 \
    "$DEPLOY_DIR/livemorph-updater.timer" /etc/systemd/system/
ENV_HASH="$(sha256sum "$ENV_FILE" | cut -d' ' -f1)"
printf '%s\n' "$ENV_HASH" | sudo tee "$PREFIX/env.sha256" >/dev/null
sudo systemctl daemon-reload
sudo systemctl enable --now livemorph-updater.timer
echo "timer active: $(systemctl is-active livemorph-updater.timer)"

# 6 - apply and verify
log "restarting with the new configuration source"
livemorph-restart >/dev/null && echo "restart OK"
log "done"
echo "edit config:   nano $ENV_FILE"
echo "apply changes: livemorph-restart"
echo "auto-apply:    every 15 min via livemorph-updater.timer"
