#!/usr/bin/env bash
# Fail early if the desktop ONNX backend slips back into the iOS target graph.
set -euo pipefail
toolchain="${1:?pass Rust toolchain}"
target="${2:?pass iOS target}"
cd "$(dirname "$0")/.."
graph="$(cargo "+$toolchain" tree --locked --target "$target" -p flspeak_ios -e normal,build --prefix none)"
if grep -E '^(tract-[^ ]+|df3-weights) v' <<< "$graph"; then
  echo "Unexpected desktop DF3 / Tract dependency in $target" >&2
  exit 1
fi
echo "Verified iOS dependency graph: no Tract or embedded DF3 ONNX weights."
