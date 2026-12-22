#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" == 1 && "$1" == --offline ]]; then
  cd integration/runtime
  mix deps.get --check-locked
  mix test --warnings-as-errors
elif [[ "$#" == 0 ]]; then
  cd integration/contracts
  CARGO_TARGET_DIR="$PWD/_build/native" mix test --warnings-as-errors --seed 41
  ./run-prod.sh live.exs
else
  echo 'Usage: scripts/check_runtime.sh [--offline]' >&2
  exit 2
fi
