#!/bin/sh
# Host-local OpenBSD launcher. OMEGAMORPH_PREFIX is used by the staging validator.
set -eu

PREFIX=${OMEGAMORPH_PREFIX:-/usr/local}
case "$PREFIX" in
  /*) ;;
  *) printf 'OMEGAMORPH_PREFIX must be absolute\n' >&2; exit 2 ;;
esac

if [ -n "${LD_LIBRARY_PATH:-}" ]; then
  LD_LIBRARY_PATH="$PREFIX/lib/omegamorph:$LD_LIBRARY_PATH"
else
  LD_LIBRARY_PATH="$PREFIX/lib/omegamorph"
fi
export LD_LIBRARY_PATH

exec "$PREFIX/libexec/omegamorph/OmegaMorph" "$@"
