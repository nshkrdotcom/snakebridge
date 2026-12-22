#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -x .venv/bin/python ]]; then uv venv --python 3.13 .venv; fi
uv pip install --python .venv/bin/python --no-deps --reinstall ../snakepit/python ./python ./integration/contracts/fixtures/python
uv pip check --python .venv/bin/python
(cd native && cargo build --locked -p snakebridge-rust-observer)
cd integration/contracts
mix deps.get --check-locked
CARGO_TARGET_DIR="$PWD/_build/native" mix run generate.exs
(cd guest && cargo build --release --locked)
CARGO_TARGET_DIR="$PWD/_build/native" mix run --no-start prepare.exs
MIX_ENV=prod CARGO_TARGET_DIR="$PWD/_build/native" mix compile --warnings-as-errors
