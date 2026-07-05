#!/bin/bash
# Double-click to run (macOS). If blocked, right-click -> Open, or run via Terminal.
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"
chmod +x ./tools/submaker.sh || true
exec /bin/bash ./tools/submaker.sh
