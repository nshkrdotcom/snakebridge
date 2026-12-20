#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  publish|hex.publish|release) echo "Flat Full is a fixture. Mixed ownership qualification is pending." >&2; exit 2 ;;
esac
repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
python3 "$repo_root/scripts/check_toolchain.py" source >&2
if [[ $# -eq 0 ]]; then
  printf '%s\n' 'Usage: scripts/weld.sh bootstrap | <Weld command> [arguments]' >&2
  exit 2
fi
stage="$(python3 "$repo_root/scripts/prepare_publication.py" "$repo_root")"
cd "$stage"
export MIX_ENV=dev
if [[ "$1" == bootstrap ]]; then
  shift
  exec mix deps.get "$@"
fi
exec mix weld "$@" --root "$stage"
