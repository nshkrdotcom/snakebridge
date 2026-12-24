#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
export MIX_ENV=dev
elixir scripts/check_boundaries.exs
mix deps.get
mix ci
scripts/check_runtime.sh --offline
(cd apps/snakebridge && mix docs --warnings-as-errors)
mix format --check-formatted
