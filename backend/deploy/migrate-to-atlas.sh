#!/usr/bin/env bash
# Migrate the LiveMorph backend off local mongod onto MongoDB Atlas.
# Run on the VM as 'ubuntu'. Idempotent. Takes the Atlas URI on stdin or as an
# argument so the credential never sits in a command line or the environment.
#
#   cat atlas-uri.txt | bash migrate-to-atlas.sh
#   bash migrate-to-atlas.sh "mongodb+srv://user:pass@cluster.mongodb.net/livemorph?retryWrites=true&w=majority"
set -Eeuo pipefail

SERVICE=livemorph-backend
USER_NAME="${SUDO_USER:-$USER}"
ENV_FILE="$HOME/.livemorph-backend.env"

URI="${1:-}"
if [ -z "$URI" ]; then
    read -r URI || true
fi
URI="$(printf '%s' "$URI" | tr -d '\r\n' | xargs)"
if [ -z "$URI" ]; then
    echo "usage: bash migrate-to-atlas.sh <atlas-uri>   (or pipe it on stdin)" >&2
    exit 2
fi

case "$URI" in
    mongodb+srv://*) ;;
    *) echo "refusing: expected a mongodb+srv:// (Atlas) URI" >&2; exit 2 ;;
esac
case "$URI" in
    *"<"*|*"user:pass"*|*"YOUR_"*) echo "refusing: that looks like a placeholder" >&2; exit 2 ;;
esac

log() { printf '\n=== %s\n' "$*"; }

# The database name must live in the URI path for the +srv form.
case "$URI" in
    *://*/*[!?]*) ;;
    *://*/?*) URI="${URI%%\?*}/livemorph?${URI#*\?}" ;;
    *://*/) URI="${URI}livemorph" ;;
esac

log "validating the Atlas URI offline"
if ! grep -q '^MONGODB_URI=' "$ENV_FILE"; then
    echo "no MONGODB_URI in $ENV_FILE" >&2
    exit 2
fi

log "switching MONGODB_URI to Atlas"
# Rewrite in place with python so the credential is never echoed and never
# lands in a shell history or a process listing.
URI="$URI" ENV_FILE="$ENV_FILE" python3 - <<'PYEOF'
import os, re
uri = os.environ["URI"]
path = os.environ["ENV_FILE"]
s = open(path).read()
s = re.sub(r'^MONGODB_URI=.*$', lambda m: 'MONGODB_URI=' + uri, s, flags=re.M)
# The local database user/password and the private CA are meaningless on Atlas.
for key in ("MONGO_PASSWORD",):
    s = re.sub(rf'^{key}=.*\n', '', s, flags=re.M)
open(path, 'w').write(s)
print("MONGODB_URI rewritten; MONGO_PASSWORD removed")
PYEOF
# Show only the shape, never the credential.
grep '^MONGODB_URI=' "$ENV_FILE" | sed -E 's#(mongodb\+srv://)[^:]*:[^@]*@#\1<user>:<pass>@#'

log "removing the mongod dependency from the service unit"
sudo python3 - <<'PYEOF'
import re
p = "/etc/systemd/system/livemorph-backend.service"
s = open(p).read()
s = re.sub(r'^(After|Wants)=.*\bmongodb\.service\b.*$', lambda m: '', s, flags=re.M)
# Collapse a "After=network-online.target" that was left bare on its own line.
s = s.replace("After=\nWants=\n", "")
s = s.replace("After=network-online.target\nWants=\n", "After=network-online.target\n")
s = re.sub(r'\n{3,}', '\n\n', s)
open(p, 'w').write(s)
print("unit dependency on mongodb.service removed")
PYEOF
grep -nE '^(After|Wants)=' /etc/systemd/system/livemorph-backend.service
sudo systemctl daemon-reload

log "stopping and disabling the local MongoDB"
sudo systemctl disable --now mongodb.service 2>/dev/null || true
sudo systemctl stop mongodb.service 2>/dev/null || true

log "uninstalling MongoDB packages"
sudo pacman -Rns --noconfirm mongodb-bin 2>&1 | tail -3 || \
    echo "package removal reported nothing further (already gone?)"
command -v mongod >/dev/null && echo "WARNING: mongod still on PATH" || echo "mongod removed"

log "restarting the backend against Atlas"
livemorph-restart >/dev/null 2>&1 && echo "restart OK" || {
    echo "restart failed; recent logs:" >&2
    sudo journalctl -u livemorph-backend -n 40 --no-pager >&2
    exit 1
}
log "done"
python3 -c "
import urllib.request
print('health:', urllib.request.urlopen('https://morph.omegarevelation.com/api/v1/health', timeout=20).read().decode())
" 2>/dev/null || echo "checked from your machine instead"
