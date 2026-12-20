#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pit_root="${1:-$repo_root/../snakepit}"
pit_root="$(cd "$pit_root" && pwd)"
python3 "$repo_root/scripts/check_toolchain.py" generate
if [[ "$(protoc-gen-elixir --version)" != "0.17.1" ]]; then
  echo 'Schema regeneration requires protoc-gen-elixir 0.17.1' >&2
  exit 1
fi
schema_dir="$pit_root/extensions/snakepit_grpc/priv/proto"
test -f "$schema_dir/snakepit_channel.proto"
work="$(mktemp -d "${TMPDIR:-/tmp}/snakebridge-schema.XXXXXX")"
mkdir -p "$work/python" "$work/elixir"
python3 -m grpc_tools.protoc -I "$schema_dir" \
  --descriptor_set_out="$work/canonical.pb" --include_imports \
  --python_out="$work/python" --grpc_python_out="$work/python" \
  "$schema_dir/snakepit_channel.proto"
protoc -I "$schema_dir" --elixir_out="plugins=grpc:$work/elixir" "$schema_dir/snakepit_channel.proto"
# Check the complete generated subtree, including extra or missing files.
diff -ru "$work/elixir" "$pit_root/extensions/snakepit_grpc/lib/generated"
cd "$pit_root/extensions/snakepit_grpc"
export MIX_ENV=dev
mix deps.get
mix run --no-start "$repo_root/scripts/schema_vectors.exs" "$work/beam.json"
PYTHONPATH="$repo_root/core/snakebridge_channel/priv/python:$repo_root/core/snakebridge_runtime/priv/python" python3 "$repo_root/scripts/check_schema.py" "$work/canonical.pb" "$work/beam.json"
printf 'Schema qualification evidence retained at %s\n' "$work"
