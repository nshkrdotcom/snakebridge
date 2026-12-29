#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
for group in ../snakepit/python/tests core/snakebridge_runtime/test/python python/tests; do
  .venv/bin/python -I -B -m unittest discover -s "$group" -v
done
tools/snakebridge_observer/.venv/bin/python -I -B -m unittest discover -s tools/snakebridge_observer/test/python -v
