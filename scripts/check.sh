#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
python3 scripts/check_toolchain.py source
export MIX_ENV=dev
export SNAKEBRIDGE_DEPENDENCY_MODE=source
elixir scripts/check_boundaries.exs
mix deps.get
mix ci
scripts/check_runtime.sh --offline
mix docs
mix format --check-formatted
