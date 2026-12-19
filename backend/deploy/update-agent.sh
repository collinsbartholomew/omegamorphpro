#!/bin/sh
# LiveMorph backend update + config agent for the Oracle VM.
# POSIX sh + curl + sha256sum only. No jq, no python, no daemon memory.
# Runs from a systemd timer (see livemorph-updater.service/.timer).
#
# On each run it does two independent things:
#   1. config: if ~/.livemorph-backend.env changed since the last run, restart
#      the service so new values take effect (no binary download).
#   2. release: if GitHub has a newer release, download it, verify the sha256,
#      swap it in, restart, and roll back automatically on a health failure.
#
# The environment file is the single source of truth:
#   ~/.livemorph-backend.env   (owned by 'ubuntu', editable without sudo)
# It is read by systemd's EnvironmentFile= and by the user's ~/.bashrc.
set -eu

REPO="${LM_REPO:-collinsbartholomew/omegamorphpro}"
PREFIX="${LM_PREFIX:-/opt/livemorph-backend}"
STATE="$PREFIX/current-version"
ETAG="$PREFIX/etag"
ENV_HASH_FILE="$PREFIX/env.sha256"
ENV_FILE="${LM_ENV_FILE:-/home/ubuntu/.livemorph-backend.env}"
SERVICE="${LM_SERVICE:-livemorph-backend}"
KEEP_RELEASES=3
HEALTH_PORT="${LM_HEALTH_PORT:-3874}"

mkdir -p "$PREFIX/releases"
umask 022

# Validate the env file with the binary itself before touching the service.
# A bad value (e.g. ALLOW_MANUAL_PAYMENTS=true in production) would otherwise
# crash-loop the backend and take the public endpoint down.
validate_config() {
    [ -n "$ENV_FILE" ] && [ -f "$ENV_FILE" ] || return 0
    BIN="${BIN:-$PREFIX/current/livemorph-backend}"
    [ -x "$BIN" ] || return 0
    LM_CHECK_OUT="$(LIVEMORPH_ENV_FILE="$ENV_FILE" "$BIN" --check-config 2>&1)" || {
        echo "update-agent: refusing to restart, config is invalid:" >&2
        echo "$LM_CHECK_OUT" >&2
        logger -t livemorph-update-agent "config rejected: $LM_CHECK_OUT" 2>/dev/null || true
        return 1
    }
    return 0
}

restart_and_check() {
    systemctl restart "$SERVICE" || return 1
    # The worker takes a moment to bind the port, so poll rather than probe once.
    i=0
    while [ $i -lt 20 ]; do
        if curl -fsS --max-time 3 "http://127.0.0.1:$HEALTH_PORT/api/v1/health" >/dev/null 2>&1; then
            return 0
        fi
        i=$((i + 1))
        sleep 1
    done
    return 1
}

# ── 1. Config drift: did the env file change since we last restarted? ────────
ENV_HASH=""
if [ -f "$ENV_FILE" ]; then
    ENV_HASH="$(sha256sum "$ENV_FILE" | cut -d' ' -f1)"
fi
CONFIG_CHANGED=0
if [ "$ENV_HASH" != "$(cat "$ENV_HASH_FILE" 2>/dev/null || true)" ]; then
    CONFIG_CHANGED=1
fi

# ── 2. Cheap release poll via ETag. A 304 costs one small request. ───────────
if [ -f "$ETAG" ]; then
    code="$(curl -sS -o "$PREFIX/release.json" -w '%{http_code}' \
        -H "If-None-Match: $(cat "$ETAG")" \
        "https://api.github.com/repos/$REPO/releases/latest" || echo 000)"
else
    code="$(curl -sS -o "$PREFIX/release.json" -w '%{http_code}' \
        "https://api.github.com/repos/$REPO/releases/latest" || echo 000)"
fi
# 404 means the repository has published no release yet: that is a valid state
# (config-only deployments), not an error. A 000/timeout is a real failure.
[ "$code" = "304" ] && [ "$CONFIG_CHANGED" = 0 ] && exit 0
if [ "$code" = "404" ]; then
    code="304"
fi
[ "$code" = "304" ] || [ "$code" = "200" ] || { echo "update-agent: poll failed ($code)" >&2; exit 1; }

tag=""
if [ "$code" = "200" ]; then
    tag="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$PREFIX/release.json" | head -n1)"
    etag="$(sed -n 's/.*"etag"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$PREFIX/release.json" | head -n1)"
    [ -n "$etag" ] && printf '%s\n' "$etag" > "$ETAG"
fi

CURRENT_TAG=""
[ -f "$STATE" ] && CURRENT_TAG="$(cat "$STATE")"

# ── 3. Nothing new and no config change: done. ───────────────────────────────
# (POSIX sh cannot AND a brace group with a test, so use a flag.)
RELEASE_IS_CURRENT=0
if [ -z "$tag" ] || [ "$tag" = "$CURRENT_TAG" ]; then RELEASE_IS_CURRENT=1; fi
if [ "$RELEASE_IS_CURRENT" = 1 ] && [ "$CONFIG_CHANGED" = 0 ]; then
    exit 0
fi

# ── 4. Download + verify + stage the new release. ────────────────────────────
if [ -n "$tag" ] && [ "$tag" != "$CURRENT_TAG" ]; then
    base="https://github.com/$REPO/releases/download/$tag"
    work="$PREFIX/releases/$tag"
    rm -rf "$work" "$work.part"
    mkdir -p "$work.part"
    curl -fsSL --retry 3 --retry-delay 2 -o "$work.part/pack.tar.gz" "$base/livemorph-backend-x86_64.tar.gz"
    curl -fsSL --retry 3 -o "$work.part/pack.tar.gz.sha256" "$base/livemorph-backend-x86_64.tar.gz.sha256"
    ( cd "$work.part" && sha256sum -c pack.tar.gz.sha256 >/dev/null )
    tar -xzf "$work.part/pack.tar.gz" -C "$work.part"
    [ -x "$work.part/livemorph-backend" ] || { echo "update-agent: payload missing binary" >&2; exit 1; }
    mv "$work.part" "$work"
    ln -sfn "$work/livemorph-backend" "$PREFIX/livemorph-backend"
    printf '%s\n' "$tag" > "$STATE"
else
    echo "update-agent: no new release, config-only run" >&2
fi

# ── 5. Restart with rollback to the previous release on failure. ────────────
if ! validate_config; then
    echo "update-agent: config left unchanged, service not restarted" >&2
    exit 1
fi
# Record the config hash as soon as the restart is issued: systemd has already
# loaded the new env, so a later health failure must not leave the hash stale
# (that would restart again on every run).
[ -n "$ENV_HASH" ] && printf '%s\n' "$ENV_HASH" > "$ENV_HASH_FILE"

previous="$CURRENT_TAG"
if ! restart_and_check; then
    echo "update-agent: restart failed, rolling back" >&2
    if [ -n "$previous" ] && [ -x "$PREFIX/releases/$previous/livemorph-backend" ]; then
        printf '%s\n' "$previous" > "$STATE"
        ln -sfn "$PREFIX/releases/$previous/livemorph-backend" "$PREFIX/livemorph-backend"
        restart_and_check || true
    fi
    exit 1
fi

# ── 6. Keep only the last few releases. ─────────────────────────────────────
ls -1t "$PREFIX/releases" 2>/dev/null | tail -n +$((KEEP_RELEASES + 1)) |
while read -r old; do rm -rf "$PREFIX/releases/$old"; done

if [ -n "$tag" ] && [ "$tag" != "$CURRENT_TAG" ]; then
    logger -t livemorph-update-agent "updated backend to $tag" 2>/dev/null || \
        echo "update-agent: updated backend to $tag"
else
    logger -t livemorph-update-agent "applied config change" 2>/dev/null || \
        echo "update-agent: applied config change"
fi
