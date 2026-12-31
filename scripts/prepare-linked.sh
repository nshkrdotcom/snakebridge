#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
UV_PROJECT_ENVIRONMENT="$PWD/.venv" uv sync --project integration/contracts --locked --python 3.13
UV_PROJECT_ENVIRONMENT="$PWD/tools/snakebridge_observer/.venv" uv sync --project tools/snakebridge_observer --locked --python 3.13
uv pip check --python .venv/bin/python
(cd native && cargo build --locked -p snakebridge-rust-observer)
cd integration/contracts
mix deps.get --check-locked
mix run --no-start authoring.exs
mix run generate.exs
(cd guest && cargo build --release --locked)
cargo build --manifest-path fixtures/semantic-native/Cargo.toml --release --locked
mix run --no-start prepare.exs
mix run --no-start prepare-reflection.exs
MIX_ENV=prod mix compile --warnings-as-errors
