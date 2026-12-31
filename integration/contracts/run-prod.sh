#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
paths=()
for app in snakebridge_contracts snakebridge snakebridge_runtime snakepit snakepit_core snakepit_pool snakepit_runtime snakepit_sub snakepit_sub_ind sub sub_host sub_agent sub_ind_core sub_core telemetry; do
  dir="_build/prod/lib/$app/ebin"
  [[ -f "$dir/$app.app" ]] || { echo "Missing $app in production build" >&2; exit 1; }
  paths+=(-pa "$dir")
done
exec elixir "${paths[@]}" "$@"
