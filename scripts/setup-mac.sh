#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if ! xcode-select -p >/dev/null 2>&1; then
    echo 'Apple Command Line Tools missing. Run xcode-select --install, finish the system installer, then retry.' >&2
    exit 1
fi
if command -v python3 >/dev/null 2>&1; then
    exec python3 -B "$ROOT/scripts/setup_mac.py" "$@"
fi
echo 'Python bootstrap unavailable. Install Python 3.12, then retry.' >&2
exit 1
