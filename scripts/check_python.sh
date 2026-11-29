#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PYTHONPATH="$repo_root/apps/snakebridge/priv/python:$repo_root/core/snakebridge_runtime/priv/python${PYTHONPATH:+:$PYTHONPATH}"
python3 -m unittest discover -s "$repo_root/core/snakebridge_runtime/test/python" -p 'test_*.py' -v
python3 -m unittest discover -s "$repo_root/apps/snakebridge/test/python" -p 'test_*.py' -v
# An optional unittest skip is useful during local editing, but this gate must
# not report full channel acceptance without the real network dependencies.
python3 "$repo_root/scripts/check_toolchain.py" grpc
