#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -x .venv/bin/python ]]; then python3.13 -m venv .venv; fi
.venv/bin/python -I -m pip install --no-deps --force-reinstall ../snakepit/python ./python ./integration/contracts/fixtures/python
.venv/bin/python -I -m pip check
(cd native && cargo build --locked -p snakebridge-rust-observer)
cd integration/contracts
mix deps.get --check-locked
CARGO_TARGET_DIR="$PWD/_build/native" mix run generate.exs
(cd guest && cargo build --release --locked)
elixir prepare.exs
MIX_ENV=prod CARGO_TARGET_DIR="$PWD/_build/native" mix compile --warnings-as-errors
