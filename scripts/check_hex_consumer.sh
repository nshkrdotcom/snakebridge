#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
python3 "$repo_root/scripts/check_toolchain.py" grpc
if [[ $# -ne 4 ]]; then
  printf '%s\n' 'Usage: scripts/check_hex_consumer.sh REGISTRY_URL PUBLIC_PEM_KEY PIT_PACKAGE_TAR BRIDGE_PACKAGE_TAR' >&2
  exit 2
fi
registry_url="$1"
public_key="$(realpath -- "$2")"
pit_tar="$(realpath -- "$3")"
bridge_tar="$(realpath -- "$4")"
python3 - "$registry_url" "$public_key" <<'PY'
import pathlib
import sys
import urllib.parse

url = urllib.parse.urlsplit(sys.argv[1])
if url.scheme != "http" or url.hostname != "127.0.0.1" or not url.port:
    raise SystemExit("Use an explicitly signed IPv4 loopback candidate registry")
if url.username or url.password or url.query or url.fragment:
    raise SystemExit("Registry URL must contain no credentials, query or fragment")
if not pathlib.Path(sys.argv[2]).is_file():
    raise SystemExit("Registry public key is missing")
PY
run_root="$(mktemp -d "${TMPDIR:-/tmp}/snake-hex-consumer.XXXXXX")"
python3 - "$repo_root" "$run_root/consumer" <<'PY'
import pathlib
import shutil
import sys

repo, consumer = map(pathlib.Path, sys.argv[1:])
ignore = shutil.ignore_patterns("deps", "_build", "mix.lock", "__pycache__")
shutil.copytree(repo / "integration" / "consumer", consumer, ignore=ignore)
fixture = repo / "integration" / "runtime"
shutil.copytree(fixture / "test", consumer / "test", dirs_exist_ok=True, ignore=ignore)
shutil.copytree(fixture / "fixtures", consumer / "fixtures", ignore=ignore)
PY
printf 'Hex consumer and evidence directory: %s\n' "$run_root"
unset MIX_BUILD_PATH MIX_BUILD_ROOT MIX_DEPS_PATH MIX_LOCKFILE MIX_PATH ERL_LIBS
unset HEX_API_KEY HEX_UNSAFE_HTTPS HEX_UNSAFE_REGISTRY HEX_NO_VERIFY_REPO_ORIGIN
unset SNAKEBRIDGE_DEPENDENCY_MODE SNAKEPIT_ARTIFACT SNAKEBRIDGE_ARTIFACT
export HEX_HOME="$run_root/hex"
export MIX_ENV=test
export SNAKE_CONSUMER_MODE=hex
cd "$run_root/consumer"
mix hex.repo set hexpm --url "$registry_url" --public-key "$public_key"
mix hex.repo show hexpm --url
mix deps.get
python3 - "$HEX_HOME" "$pit_tar" "$bridge_tar" "$run_root" <<'PY'
import hashlib
import json
import pathlib
import sys

home, pit, bridge, run = map(pathlib.Path, sys.argv[1:])
evidence = {}
for package, expected in [("snakepit", pit), ("snakebridge", bridge)]:
    cached = home / "packages" / "hexpm" / f"{package}-1.0.0.tar"
    expected_hash = hashlib.sha256(expected.read_bytes()).hexdigest()
    actual_hash = hashlib.sha256(cached.read_bytes()).hexdigest()
    if actual_hash != expected_hash:
        raise SystemExit(f"Hex consumed different {package} package bytes")
    evidence[package] = {"sha256": actual_hash, "version": "1.0.0"}
(run / "package_hashes.json").write_text(json.dumps(evidence, indent=2) + "\n")
PY
mix compile --warnings-as-errors
mix test test/composition_test.exs test/compiler_contract_test.exs test/runtime_test.exs \
  --warnings-as-errors --include grpc
printf '%s\n' 'Ordinary signed Hex consumer checks completed against the supplied exact package bytes.'
