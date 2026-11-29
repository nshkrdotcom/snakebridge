#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
profile="${1:-local}"
if [[ $# -gt 0 ]]; then shift; fi
config=""
case "$profile" in
  --offline) python3 "$repo_root/scripts/check_toolchain.py" source ;;
  local|--remote|--owned) python3 "$repo_root/scripts/check_toolchain.py" grpc ;;
  *) printf '%s\n' 'Usage: scripts/check_runtime.sh [--offline|local|--remote|--owned] [--config FILE]' >&2; exit 2 ;;
esac
if [[ "$profile" == --remote || "$profile" == --owned ]]; then
  [[ $# -eq 2 && "$1" == --config && -f "$2" ]] || { echo 'Explicit --config FILE required' >&2; exit 2; }
  config="$(realpath -- "$2")"
else
  [[ $# -eq 0 ]] || { echo 'Unexpected arguments' >&2; exit 2; }
fi
if [[ "$profile" == --owned ]]; then
  for executable in systemd-run systemctl timeout sync find env; do
    command -v "$executable" >/dev/null || { echo "Owned fixture requires $executable" >&2; exit 2; }
  done
  [[ -r /sys/fs/cgroup/cgroup.controllers ]] || { echo 'Owned fixture requires cgroup v2' >&2; exit 2; }
fi
unset MIX_BUILD_PATH MIX_BUILD_ROOT MIX_DEPS_PATH MIX_LOCKFILE MIX_PATH ERL_LIBS
export MIX_ENV=test
fixture="$repo_root/integration/runtime"
if [[ -n "$config" ]]; then
  # Sibling directory preserves all existing relative Mix paths. Trusted user
  # config belongs only to this run, never to the source fixture or environment.
  fixture="$(mktemp -d "$repo_root/integration/.runtime-XXXXXX")"
  trap 'rm -rf -- "$fixture"' EXIT
  python3 - "$repo_root/integration/runtime" "$fixture" "$config" <<'PYFIX'
from pathlib import Path
import shutil, sys
source, target, config = map(Path, sys.argv[1:])
shutil.copytree(source, target, dirs_exist_ok=True,
                ignore=shutil.ignore_patterns("deps", "_build", "mix.lock", "__pycache__"))
shutil.copyfile(config, target / "config" / "local.exs")
PYFIX
fi
cd "$fixture"
mix deps.get
mix compile --warnings-as-errors
case "$profile" in
  --offline) mix test test/compiler_contract_test.exs --warnings-as-errors ;;
  local) mix test test/compiler_contract_test.exs test/runtime_test.exs --warnings-as-errors --include grpc ;;
  --remote) mix test test/remote_test.exs --warnings-as-errors --include remote ;;
  --owned) mix test test/owned_test.exs --warnings-as-errors --include systemd ;;
esac
