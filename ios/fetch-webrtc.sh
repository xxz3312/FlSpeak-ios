#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
version=154.0.0
sha=a2bcdda93578c82452ceb6e49d54a2746e1bcb4caf7c2fa601ffac8028b58c16
dest="$PWD/build/webrtc-device"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$dest"
curl --fail --location --retry 3 "https://github.com/stasel/WebRTC/releases/download/$version/WebRTC-M154.xcframework.zip" -o "$tmp/WebRTC.zip"
if command -v sha256sum >/dev/null 2>&1; then
  echo "$sha  $tmp/WebRTC.zip" | sha256sum --check -
else
  echo "$sha  $tmp/WebRTC.zip" | shasum -a 256 -c -
fi
unzip -q "$tmp/WebRTC.zip" -d "$tmp"
python3 - "$tmp" "$dest" "${1:-}" <<'PY'
import pathlib, plistlib, shutil, sys
root = pathlib.Path(sys.argv[1])
dest = pathlib.Path(sys.argv[2])
frameworks = list(root.rglob("WebRTC.xcframework"))
assert len(frameworks) == 1, frameworks
xc = frameworks[0]
info = plistlib.loads((xc / "Info.plist").read_bytes())
device = [x for x in info["AvailableLibraries"] if x["SupportedPlatform"] == "ios" and not x.get("SupportedPlatformVariant") and "arm64" in x["SupportedArchitectures"]]
assert len(device) == 1, device
entry = device[0]
src = xc / entry["LibraryIdentifier"] / entry["LibraryPath"]
assert (src / "WebRTC").is_file()
if sys.argv[3] == "--xcframework":
    full = dest.parent / "WebRTC.xcframework"
    if full.exists(): shutil.rmtree(full)
    shutil.copytree(xc, full, symlinks=True)
target = dest / "WebRTC.framework"
if target.exists(): shutil.rmtree(target)
shutil.copytree(src, target, symlinks=True)
licenses = dest / "Licenses"
licenses.mkdir(exist_ok=True)
for f in root.rglob("*"):
    if f.is_file() and f.name.lower().startswith(("license", "notice")):
        shutil.copy2(f, licenses / (str(f.relative_to(root)).replace("/", "_")))
PY
file "$dest/WebRTC.framework/WebRTC" | grep -E 'Mach-O.*arm64'
