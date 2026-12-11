#!/usr/bin/env bash
set -euo pipefail
exec python3 -B -u "$(dirname "$0")/ios_verify.py" "$@"
