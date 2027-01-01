#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
ios="$root/ios"
build="$ios/build"
target=aarch64-apple-ios
export IPHONEOS_DEPLOYMENT_TARGET=26.0

if [[ "${1:-}" == "--preflight" ]]; then
  swift --version
  bash -n "$ios/build-icons-linux.sh"
  swift package --package-path "$ios" dump-package >/dev/null
  swiftc -frontend -parse "$ios"/App/*.swift
  swiftc -frontend -parse -D FLS_NATIVE_WEBRTC "$ios"/App/*.swift
  swiftc -frontend -parse "$ios"/Broadcast/*.swift
  bash -n "$ios/fetch-webrtc.sh"
  python3 -c 'import plistlib,sys; plistlib.load(open(sys.argv[1], "rb"))' "$ios/App/Info.plist"
  echo "Swift source parse, SwiftPM manifest and plist passed; no iOS compilation was performed."
  exit 0
fi

# xtool installs a user-provided, licensed Xcode SDK here. No SDK is bundled.
sdk_bundle="${XDG_CONFIG_HOME:+$XDG_CONFIG_HOME/swiftpm}/swift-sdks/darwin.artifactbundle"
if [[ -z "${XDG_CONFIG_HOME:-}" ]]; then
  sdk_bundle="$HOME/.swiftpm/swift-sdks/darwin.artifactbundle"
fi
if [[ ! -f "$sdk_bundle/swift-sdk.json" ]]; then
  echo "iOS SDK missing: install darwin.xtoolsdk or run xtool sdk install --slim /path/to/Xcode.xip" >&2
  exit 1
fi
sdk_root="$(python3 - "$sdk_bundle" <<'PY'
import json, pathlib, sys
bundle = pathlib.Path(sys.argv[1])
definition = json.loads((bundle / "swift-sdk.json").read_text())
print((bundle / definition["targetTriples"]["arm64-apple-ios"]["sdkRootPath"]).resolve(strict=True))
PY
)"
test -d "$sdk_root/System/Library/Frameworks/SwiftUI.framework"
mkdir -p "$build"
# Compile and validate assets before the expensive cross-compilation.
rm -rf "$build/icon-assets"
mkdir -p "$build/icon-assets"
bash "$ios/build-icons-linux.sh" "$build/icon-assets" "$build/icon-info.plist"
export CARGO_TARGET_DIR="$build/linux-target"
toolchain="$(sed -nE 's/^channel *= *"([^"]+)".*/\1/p' plugins/flspeak_ffi/rust/rust-toolchain.toml)"
test -n "$toolchain"
rustup toolchain install "$toolchain" --profile minimal
rustup target add --toolchain "$toolchain" "$target"
bash "$ios/check-deps.sh" "$toolchain" "$target"
clang_bin="$(dirname "$(command -v swiftc)")/clang"
if [[ ! -x "$clang_bin" ]]; then clang_bin="$(command -v clang)"; fi
ar_bin="$(dirname "$clang_bin")/llvm-ar"
if [[ ! -x "$ar_bin" ]]; then ar_bin="$(command -v llvm-ar)"; fi
(
  export SDKROOT="$sdk_root"
  export CC_aarch64_apple_ios="$clang_bin" AR_aarch64_apple_ios="$ar_bin"
  export CFLAGS_aarch64_apple_ios="-target arm64-apple-ios26.0 -isysroot $sdk_root"
  export CXXFLAGS_aarch64_apple_ios="$CFLAGS_aarch64_apple_ios"
  export BINDGEN_EXTRA_CLANG_ARGS_aarch64_apple_ios="$CFLAGS_aarch64_apple_ios"
  cargo "+$toolchain" rustc --locked --release -p flspeak_ios --target "$target" -- --print native-static-libs 2>&1 | tee "$build/linux-rust.log"
)
test -s "$CARGO_TARGET_DIR/$target/release/libflspeak_ios.a"

# Include the native link flags reported by rustc (frameworks/libraries vary with the dependency graph).
native_flags=()
while IFS= read -r token; do
  native_flags+=(-Xlinker "$token")
done < <(python3 - "$build/linux-rust.log" <<'PY'
import re, shlex, sys
log = open(sys.argv[1]).read()
matches = re.findall(r"native-static-libs: ([^\r\n]+)", log)
if matches:
    for token in shlex.split(matches[-1]):
        print(token)
PY
)
unset SDKROOT
if [[ "${FLS_NATIVE_WEBRTC:-0}" == 1 ]]; then
  bash "$ios/fetch-webrtc.sh"
fi
swift build --package-path "$ios" --scratch-path "$build/linux-swift" --swift-sdk arm64-apple-ios --configuration release --build-system native -Xlinker -dead_strip "${native_flags[@]}"
bin_dir="$(swift build --package-path "$ios" --scratch-path "$build/linux-swift" --swift-sdk arm64-apple-ios --configuration release --build-system native --show-bin-path)"
test -s "$bin_dir/FlSpeak"
file "$bin_dir/FlSpeak"
file "$bin_dir/FlSpeak" | grep -E 'Mach-O.*arm64'
# Package only the app. Never package the Apple SDK or the Rust build directory.
payload="$build/linux-package/Payload"
app="$payload/FlSpeak.app"
rm -rf "$build/linux-package"
mkdir -p "$app"
install -m 755 "$bin_dir/FlSpeak" "$app/FlSpeak"
bash "$ios/strip-app.sh" "$app/FlSpeak"
bash "$ios/fetch-coreml.sh" "$build/coreml"
cp -R "$build/coreml/DeepFilterNet3-Streaming.mlpackage" "$app/"
mkdir -p "$app/CoreML-Licenses"
cp "$build/coreml/LICENSE-APACHE" "$build/coreml/LICENSE-MIT" "$app/CoreML-Licenses/"
cp -R "$build/icon-assets/." "$app/"
if [[ "${FLS_NATIVE_WEBRTC:-0}" == 1 ]]; then
  test -s "$bin_dir/FlSpeakBroadcast"
  mkdir -p "$app/Frameworks" "$app/PlugIns/FlSpeakBroadcast.appex" "$app/WebRTC-Licenses"
  cp -R "$build/webrtc-device/WebRTC.framework" "$app/Frameworks/"
  cp -R "$build/webrtc-device/Licenses/." "$app/WebRTC-Licenses/"
  install -m 755 "$bin_dir/FlSpeakBroadcast" "$app/PlugIns/FlSpeakBroadcast.appex/FlSpeakBroadcast"
  cp "$ios/Broadcast/Info.plist" "$app/PlugIns/FlSpeakBroadcast.appex/Info.plist"
  file "$app/PlugIns/FlSpeakBroadcast.appex/FlSpeakBroadcast" | grep -E 'Mach-O.*arm64'
fi
python3 - "$ios/App/Info.plist" "$ios/project.yml" "$app/Info.plist" "$build/icon-info.plist" <<'PY'
import plistlib, re, sys
with open(sys.argv[1], "rb") as f:
    info = plistlib.load(f)
project = open(sys.argv[2]).read()
def setting(name):
    return re.search(r'^\s*' + name + r':\s*"?([^"\s]+)"?\s*$', project, re.M).group(1)
info.update(CFBundleExecutable="FlSpeak", CFBundleName="FlSpeak",
    CFBundleIdentifier=setting("PRODUCT_BUNDLE_IDENTIFIER"),
    CFBundleShortVersionString=setting("MARKETING_VERSION"),
    CFBundleVersion=setting("CURRENT_PROJECT_VERSION"),
    MinimumOSVersion=setting("IPHONEOS_DEPLOYMENT_TARGET"),
    CFBundleSupportedPlatforms=["iPhoneOS"],
    UIDeviceFamily=[1, 2], UIRequiredDeviceCapabilities=["arm64"])
with open(sys.argv[4], "rb") as f:
    info.update(plistlib.load(f))
with open(sys.argv[3], "wb") as f:
    plistlib.dump(info, f)
PY
version="$(python3 - "$app/Info.plist" <<'PY'
import plistlib, re, sys
version = plistlib.load(open(sys.argv[1], "rb"))["CFBundleShortVersionString"]
assert re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version), version
print(version)
PY
)"
if [[ "${FLS_NATIVE_WEBRTC:-0}" == 1 ]]; then
  python3 - "$app/PlugIns/FlSpeakBroadcast.appex/Info.plist" "$app/Info.plist" <<'PY'
import plistlib, sys
p = sys.argv[1]
info = plistlib.load(open(p, "rb"))
app = plistlib.load(open(sys.argv[2], "rb"))
for key in ("CFBundleVersion", "CFBundleShortVersionString", "MinimumOSVersion"):
    info[key] = app[key]
with open(p, "wb") as f: plistlib.dump(info, f)
PY
  ipa="$build/FlSpeak-iOS-v${version}-screen-share-unsigned.ipa"
else
  ipa="$build/FlSpeak-iOS-v${version}-unsigned.ipa"
fi
rm -f "$ipa"
(cd "$build/linux-package" && zip -q -r "$ipa" Payload)
unzip -t "$ipa"
echo "Unsigned IPA: $ipa"


