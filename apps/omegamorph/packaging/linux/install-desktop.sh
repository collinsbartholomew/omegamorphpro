#!/usr/bin/env bash
# Install per-user desktop metadata that points at this extracted package.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
: "${HOME:?HOME must be set for per-user desktop installation}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
case "$DATA_HOME" in
  /*) ;;
  *) printf 'XDG_DATA_HOME must be an absolute path\n' >&2; exit 2 ;;
esac

APPLICATIONS="$DATA_HOME/applications"
ICONS="$DATA_HOME/icons/hicolor/scalable/apps"
mkdir -p "$APPLICATIONS" "$ICONS"
install -m 0644 "$ROOT/share/icons/hicolor/scalable/apps/omegamorph.svg" "$ICONS/omegamorph.svg"

# Desktop Exec quoting requires escaping these characters inside a quoted path.
EXEC_PATH="$ROOT/bin/omegamorph"
EXEC_PATH="${EXEC_PATH//\\/\\\\}"
EXEC_PATH="${EXEC_PATH//\"/\\\"}"
EXEC_PATH="${EXEC_PATH//\$/\\$}"
EXEC_PATH="${EXEC_PATH//\`/\\\`}"
while IFS= read -r line || [[ -n "$line" ]]; do
  case "$line" in
    Exec=*) printf 'Exec="%s" %%u\n' "$EXEC_PATH" ;;
    *) printf '%s\n' "$line" ;;
  esac
done < "$ROOT/share/applications/omegamorph.desktop" > "$APPLICATIONS/omegamorph.desktop"
chmod 0644 "$APPLICATIONS/omegamorph.desktop"

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$APPLICATIONS" || printf 'warning: desktop database refresh failed\n' >&2
fi
if command -v xdg-mime >/dev/null 2>&1; then
  registered=0
  declare -A REGISTERED_SCHEMES=()
  # Register the native application scheme and the configured product scheme
  # (the product literal below is rewritten by package.sh when PRODUCT_ID is
  # not the default). Each registration only runs when the packaged desktop
  # entry actually declares the scheme.
  if grep -qF 'x-scheme-handler/omegamorph;' "$APPLICATIONS/omegamorph.desktop"; then
    xdg-mime default omegamorph.desktop x-scheme-handler/omegamorph
    REGISTERED_SCHEMES[omegamorph]=1
    registered=$((registered + 1))
  fi
  if grep -qF 'x-scheme-handler/secondary;' "$APPLICATIONS/omegamorph.desktop"; then
    xdg-mime default omegamorph.desktop x-scheme-handler/secondary
    REGISTERED_SCHEMES[secondary]=1
    registered=$((registered + 1))
  fi
  # Register any further declared scheme; only valid URI schemes are accepted.
  mime_line=""
  while IFS= read -r line; do
    [[ "$line" == MimeType=* ]] && mime_line="${line#MimeType=}"
  done < "$APPLICATIONS/omegamorph.desktop"
  IFS=';' read -ra MIME_ENTRIES <<< "$mime_line"
  for entry in "${MIME_ENTRIES[@]}"; do
    case "$entry" in
      x-scheme-handler/*)
        scheme="${entry#x-scheme-handler/}"
        # The explicit registrations above preserve the static package gate;
        # do not invoke xdg-mime for those schemes a second time here.
        if [[ -n "${REGISTERED_SCHEMES[$scheme]:-}" ]]; then
          continue
        fi
        if [[ "$scheme" =~ ^[a-z][a-z0-9+.-]{0,63}$ ]]; then
          xdg-mime default omegamorph.desktop "x-scheme-handler/$scheme"
          registered=$((registered + 1))
        else
          printf 'warning: skipping invalid URI scheme in desktop entry: %s\n' "$scheme" >&2
        fi
        ;;
    esac
  done
  [[ "$registered" -ge 1 ]] || printf 'warning: no declared URL schemes were registered\n' >&2
else
  printf 'warning: xdg-mime is unavailable; register the declared x-scheme-handler entries manually\n' >&2
fi

printf 'Installed per-user launcher: %s\n' "$APPLICATIONS/omegamorph.desktop"
printf 'Keep the extracted package at: %s\n' "$ROOT"
