#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
scripts/weld.sh bootstrap
scripts/weld.sh setup
scripts/weld.sh plan --artifact snakebridge --format json
scripts/weld.sh project --artifact snakebridge --kind full
projection="$(scripts/weld.sh path --artifact snakebridge --kind full)"
elixir scripts/check_projection.exs snakebridge "$projection"
scripts/weld.sh verify --artifact snakebridge --fresh --context bridge-published "$@"
