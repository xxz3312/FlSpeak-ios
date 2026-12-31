#!/usr/bin/env bash
# Strip local/debug symbols from the final unsigned Mach-O, before signing.
# Keep external symbols and dyld metadata; do not use --strip-all.
set -euo pipefail
binary="${1:?pass unsigned iOS executable}"
test -s "$binary"
before="$(wc -c < "$binary" | tr -d ' ')"
if [[ "$(uname -s)" == Darwin ]]; then
  xcrun strip -S -x "$binary"
else
  strip_bin="$(dirname "$(command -v swiftc)")/llvm-strip"
  if [[ ! -x "$strip_bin" ]]; then strip_bin="$(command -v llvm-strip)"; fi
  "$strip_bin" -S -x "$binary"
fi
file "$binary" | grep -E 'Mach-O.*arm64'
after="$(wc -c < "$binary" | tr -d ' ')"
echo "Final executable: $before -> $after bytes (saved $((before - after)))"
