#!/usr/bin/env bash
# vslim — portable Vivaldi slimmer (Linux entry point).
# The engine is Python 3.8+; everything else is plain shell.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

die() {
  printf 'vslim.sh: error: %s\n' "$*" >&2
  exit 2
}

PY="${VSLIM_PYTHON:-}"
if [[ -z "$PY" ]]; then
  for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1; then
      PY="$candidate"
      break
    fi
  done
fi
[[ -n "$PY" ]] || die "Python 3.8+ is required (install python3)"

"$PY" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 8) else 1)' \
  || die "Python 3.8+ is required; found $("$PY" --version 2>&1)"

exec "$PY" "$HERE/lib/vslim.py" "$@"
