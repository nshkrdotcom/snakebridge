#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ $# -gt 1 ]]; then
  printf '%s\n' 'Usage: scripts/check_runtime.sh [--offline|--remote|--owned]' >&2
  exit 2
fi
profile="${1:-local}"
case "$profile" in
  --offline) python3 "$repo_root/scripts/check_toolchain.py" source ;;
  local|--remote|--owned) python3 "$repo_root/scripts/check_toolchain.py" grpc ;;
  *) printf '%s\n' 'Usage: scripts/check_runtime.sh [--offline|--remote|--owned]' >&2; exit 2 ;;
esac
if [[ "$profile" == "--remote" ]]; then
  : "${SNAKEBRIDGE_REMOTE_ENDPOINT:?Configure the independently managed TLS endpoint}"
  : "${SNAKEBRIDGE_REMOTE_WORKER_ID:?Configure its stable worker identity}"
  : "${SNAKEBRIDGE_REMOTE_TOKEN_FILE:?Configure a local bearer-token file}"
  : "${SNAKEBRIDGE_REMOTE_CA_FILE:?Configure the peer CA file}"
fi
if [[ "$profile" == "--owned" ]]; then
  if [[ "${SNAKEBRIDGE_RUN_SYSTEMD:-}" != "1" ]]; then
    printf '%s\n' 'Owned qualification starts and reclaims a real containment unit; set SNAKEBRIDGE_RUN_SYSTEMD=1 explicitly.' >&2
    exit 2
  fi
  : "${SNAKEBRIDGE_SYSTEMD_USER:?Configure the local service account for the owned host fixture}"
  for executable in systemd-run systemctl timeout sync find env; do
    if ! command -v "$executable" >/dev/null; then
      printf 'Owned qualification requires %s\n' "$executable" >&2
      exit 2
    fi
  done
  if [[ ! -r /sys/fs/cgroup/cgroup.controllers ]]; then
    printf '%s\n' 'Owned qualification requires a unified cgroup v2 system manager.' >&2
    exit 2
  fi
fi
unset MIX_BUILD_PATH MIX_BUILD_ROOT MIX_DEPS_PATH MIX_LOCKFILE MIX_PATH ERL_LIBS
export SNAKEBRIDGE_DEPENDENCY_MODE=source
export MIX_ENV=test
cd "$repo_root/integration/runtime"
mix deps.get
mix compile --warnings-as-errors
case "$profile" in
  --offline)
    mix test test/compiler_contract_test.exs --warnings-as-errors ;;
  local)
    mix test test/compiler_contract_test.exs test/runtime_test.exs --warnings-as-errors --include grpc ;;
  --remote)
    mix test test/remote_test.exs --warnings-as-errors --include remote ;;
  --owned)
    mix test test/owned_test.exs --warnings-as-errors --include systemd ;;
esac
printf '%s\n' 'Public binding/runtime integration completed for the selected explicit profiles.'
if [[ "$profile" != "--owned" ]]; then
  printf '%s\n' 'Owned workload reclamation requires the explicit --owned Systemd lifecycle qualification.'
fi
