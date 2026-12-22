#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
.venv/bin/python -I -m unittest discover -s ../snakepit/python/tests -v
for group in core/snakebridge_runtime tools/snakebridge_observer; do
  PYTHONPATH="$PWD/tools/snakebridge_observer/priv/python" .venv/bin/python -s -m unittest discover -s "$group/test/python" -v
done
