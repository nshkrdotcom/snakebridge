#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
paths="$repo_root/core/snakebridge_channel/priv/python:$repo_root/core/snakebridge_runtime/priv/python:$repo_root/tools/snakebridge_observer/priv/python"
for group in core/snakebridge_runtime apps/snakebridge tools/snakebridge_observer; do
  PYTHONPATH="$paths" python3 -m unittest discover -s "$repo_root/$group/test/python" -p 'test_*.py' -v
done
python3 "$repo_root/scripts/check_toolchain.py" grpc
