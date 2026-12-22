#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../integration/runtime"
mix deps.get --check-locked
MIX_ENV=prod CARGO_TARGET_DIR="$PWD/../contracts/_build/native" mix compile --warnings-as-errors
cd ../contracts
paths=(-pa _build/prod/lib/snakebridge_contracts/ebin)
for dir in ../runtime/_build/prod/lib/*/ebin; do
  paths+=(-pa "$dir")
done
exec elixir "${paths[@]}" full.exs
