#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# prefer python3
PY="${PYTHON:-python3}"

echo "Building share_pack..."
"$PY" "./build_share_pack.py"
echo "Done."
read -n 1 -s -r -p "Press any key to exit..."
echo
