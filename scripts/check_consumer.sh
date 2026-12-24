#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../integration/consumer"
mix deps.get
mix test --warnings-as-errors test/composition_test.exs
