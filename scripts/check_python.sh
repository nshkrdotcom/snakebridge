#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
for group in ../snakepit/python/tests core/snakebridge_runtime/test/python tools/snakebridge_observer/test/python; do
  .venv/bin/python -I -m unittest discover -s "$group" -v
done
