#!/usr/bin/env bash
set -euo pipefail
if [ "$#" -lt 1 ]; then
  echo "Usage: examples/run_all.sh ABS_SELECTED_MIX --tool-receipt ABS_TOOLS --command-output ABS_FRESH_EVIDENCE [selection]" >&2
  exit 2
fi
case "$1" in /*) bridge_mix="$1" ;; *) echo "absolute selected Mix path required" >&2; exit 2 ;; esac
shift
cd -- "${BASH_SOURCE[0]%/*}"
exec "$bridge_mix" run --no-compile --no-start run.exs "$@"
