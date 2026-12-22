#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
paths=()
for dir in _build/prod/lib/*/ebin; do
  [[ "$dir" == */boundary/ebin ]] || paths+=(-pa "$dir")
done
exec elixir "${paths[@]}" "$@"
