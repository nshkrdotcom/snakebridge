#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../integration/contracts"
exec ./run-prod.sh full.exs
