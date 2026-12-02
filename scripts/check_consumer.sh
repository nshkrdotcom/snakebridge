#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
python3 "$repo_root/scripts/check_toolchain.py" grpc
if [[ $# -ne 2 ]]; then
  printf '%s\n' 'Usage: scripts/check_consumer.sh SNAKEPIT_FULL_PROJECT SNAKEBRIDGE_FULL_PROJECT' >&2
  exit 2
fi
pit_artifact="$(cd -- "$1" && pwd)"
bridge_artifact="$(cd -- "$2" && pwd)"
elixir "$repo_root/scripts/check_projection.exs" snakepit "$pit_artifact"
elixir "$repo_root/scripts/check_projection.exs" snakebridge "$bridge_artifact"
run_root="$(mktemp -d "${TMPDIR:-/tmp}/snake-consumer.XXXXXX")"
python3 - "$repo_root" "$pit_artifact" "$bridge_artifact" "$run_root" <<'PY'
import pathlib
import shutil
import sys

repo, pit, bridge, run = map(pathlib.Path, sys.argv[1:])
ignore = shutil.ignore_patterns("deps", "_build", ".git", ".weld", ".blitz", "doc", "__pycache__")
shutil.copytree(pit, run / "artifacts" / "snakepit", ignore=ignore)
shutil.copytree(bridge, run / "artifacts" / "snakebridge", ignore=ignore)
shutil.copytree(repo / "integration" / "consumer", run / "consumer",
                ignore=shutil.ignore_patterns("deps", "_build", "mix.lock"))
project = run / "consumer" / "mix.exs"
source = project.read_text()
old = 'defp deps, do: [{:snakepit, "~> 1.0.0"}, {:snakebridge, "~> 1.0.0"}]'
new = 'defp deps, do: [{:snakepit, path: "../artifacts/snakepit", override: true}, {:snakebridge, path: "../artifacts/snakebridge"}]'
if source.count(old) != 1:
    raise SystemExit("consumer declaration changed")
project.write_text(source.replace(old, new))
fixture = repo / "integration" / "runtime"
shutil.copytree(fixture / "test", run / "consumer" / "test", dirs_exist_ok=True, ignore=ignore)
shutil.copytree(fixture / "fixtures", run / "consumer" / "fixtures", ignore=ignore)
PY
printf 'Detached consumer and evidence directory: %s\n' "$run_root"
unset MIX_BUILD_PATH MIX_BUILD_ROOT MIX_DEPS_PATH MIX_LOCKFILE MIX_PATH ERL_LIBS
export MIX_ENV=test
cd "$run_root/consumer"
mix deps.get
mix compile --warnings-as-errors
# Explicit paths matter: ExUnit --include grpc overrides other exclusions on
# a test also tagged remote/systemd. Never load those host profiles by accident.
mix test test/composition_test.exs test/compiler_contract_test.exs test/runtime_test.exs \
  --warnings-as-errors --include grpc
python3 "$repo_root/scripts/check_job_recovery.py" "$PWD"
printf '%s\n' 'Detached path-consumer checks completed. Exact Hex consumption is a separate gate.'
