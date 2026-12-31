#!/usr/bin/env bash
set -euo pipefail
# SDK sources must be private, authorized by the user, and never printed or cached.
temp="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/flspeak-sdk.XXXXXXXX")"
trap 'rm -rf -- "$temp"' EXIT

download() {
  curl --fail --silent --location --retry 2 --proto '=https' --proto-redir '=https' "$1" -o "$2" ||
    { echo "::error::Private SDK download failed; check the authorized URL and expiry." >&2; exit 1; }
}

verify() {
  local hash="$1" path="$2"
  [[ "$hash" =~ ^[[:xdigit:]]{64}$ ]] || { echo "::error::Invalid SHA-256 digest." >&2; exit 1; }
  printf '%s  %s\n' "${hash,,}" "$path" | sha256sum -c -
}

if [[ -n "${XTOOL_SDK_URL:-}" ]]; then
  echo "Installing prebuilt slim SDK..."
  [[ "${XTOOL_SDK_SHA256:-}" =~ ^[[:xdigit:]]{64}$ ]] || { echo "::error::Missing or invalid SDK SHA-256 digest." >&2; exit 1; }
  archive="$temp/darwin.xtoolsdk.tar.gz"
  download "$XTOOL_SDK_URL" "$archive"
  verify "$XTOOL_SDK_SHA256" "$archive"
  # Preserve legitimate in-bundle symlinks, reject archive paths/links outside the
  # extraction directory, and disallow device nodes. Python >=3.12 is on Ubuntu 24.04.
  python3 - "$archive" "$temp" <<'PY'
import pathlib, sys, tarfile
with tarfile.open(sys.argv[1], "r:gz") as tar:
    for entry in tar.getmembers():
        path = pathlib.PurePosixPath(entry.name)
        if not path.parts or path.parts[0] != "darwin.xtoolsdk" or ".." in path.parts:
            raise ValueError("Expected a single darwin.xtoolsdk directory in the archive")
    tar.extractall(sys.argv[2], filter="data")
PY
  rm -f "$archive"
  sdk="$temp/darwin.xtoolsdk"
  test -f "$sdk/swift-sdk.json"
  test -f "$sdk/darwin-sdk-version.txt"
  test -d "$sdk/Developer"
  # Prebuilt bundles created for another Linux host cannot supply a usable linker.
  linker="$sdk/toolset/bin/ld64.lld"
  test -x "$linker"
  # xtool 1.27 wraps the real ELF linker with a platform-aware shell script.
  if [[ -x "$sdk/toolset/bin/orig/ld64.lld" ]]; then
    linker="$sdk/toolset/bin/orig/ld64.lld"
  fi
  file -L "$linker" | grep -E 'ELF.*x86-64'
  # Run the linker trampoline and verify the macro server before installation.
  "$sdk/toolset/bin/ld64.lld" --version
  test -x "$sdk/OpenAppleMacrosServer"
  xtool sdk install "$sdk"
elif [[ -n "${XCODE_XIP_URL:-}" ]]; then
  echo "Extracting slim SDK from Xcode XIP..."
  xip="$temp/Xcode.xip"
  download "$XCODE_XIP_URL" "$xip"
  if [[ -n "${XCODE_XIP_SHA256:-}" ]]; then
    verify "$XCODE_XIP_SHA256" "$xip"
  fi
  xtool sdk install --slim "$xip"
else
  echo "::error::No authorized SDK source. See ios/LINUX.md." >&2
  exit 1
fi

xtool sdk status
swift sdk list
df -h .
