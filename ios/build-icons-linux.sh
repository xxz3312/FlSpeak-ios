#!/usr/bin/env bash
set -euo pipefail
ios="$(cd "$(dirname "$0")" && pwd)"
app="$1"
partial="$2"
# Host-only open-source actool implementation, pinned to the revision with
# universal single-size dark/tinted renditions and the matching AssetKit fork.
revision=0f901d78eec97e80aa71fbbbb7116f49b70f2191
src="$ios/build/darwin-tools-$revision"
if [[ ! -d "$src/tools/darwin-tools" ]]; then
  rm -rf "$src"
  git init -q "$src"
  git -C "$src" remote add origin https://github.com/joshuaswarren/omarchy-apple-dev.git
  git -C "$src" sparse-checkout init --cone
  git -C "$src" sparse-checkout set tools/darwin-tools
  git -C "$src" fetch --depth=1 --filter=blob:none origin "$revision"
  git -C "$src" checkout --detach FETCH_HEAD
fi
test "$(git -C "$src" rev-parse HEAD)" = "$revision"
package="$src/tools/darwin-tools"
swift build --package-path "$package" --configuration release --product actool --jobs 2 --force-resolved-versions
bin="$(swift build --package-path "$package" --configuration release --show-bin-path)"
"$bin/actool" --compile "$app" --platform iphoneos \
  --target-device iphone --target-device ipad --minimum-deployment-target 26.0 \
  --app-icon AppIcon --output-partial-info-plist "$partial" "$ios/App/Assets.xcassets"
python3 - "$app/Assets.car" "$partial" <<'PY'
import pathlib, plistlib, sys
car = pathlib.Path(sys.argv[1]).read_bytes()
assert car.startswith(b"BOMStore"), "Invalid compiled asset catalog"
for variant in (b"AppIcon-dark.png", b"AppIcon-tinted.png"):
    assert variant in car, f"Missing appearance rendition: {variant}"
with open(sys.argv[2], "rb") as f:
    info = plistlib.load(f)
for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
    assert info[key]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon", key
print("Verified compiled light/dark/tinted icon catalog and plist registration")
PY
