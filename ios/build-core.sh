#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export IPHONEOS_DEPLOYMENT_TARGET=26.0
export CARGO_TARGET_DIR="$PWD/ios/build/target"
targets=(aarch64-apple-ios)
if [[ "${1:-}" == "--simulator" ]]; then targets+=(aarch64-apple-ios-sim); fi
# Use the upstream toolchain pin from the Rust plugin.
toolchain="$(sed -nE 's/^channel *= *"([^"]+)".*/\1/p' plugins/flspeak_ffi/rust/rust-toolchain.toml)"
if [[ -z "$toolchain" ]]; then toolchain=stable; fi
rustup toolchain install "$toolchain" --profile minimal
rustup target add --toolchain "$toolchain" "${targets[@]}"
mkdir -p ios/build
args=()
for target in "${targets[@]}"; do
  bash ios/check-deps.sh "$toolchain" "$target"
  cargo "+$toolchain" build --locked --release -p flspeak_ios --target "$target"
  args+=(-library "$CARGO_TARGET_DIR/$target/release/libflspeak_ios.a" -headers "$PWD/ios/bridge/include")
done
rm -rf ios/build/FlSpeakCore.xcframework
xcodebuild -create-xcframework "${args[@]}" -output ios/build/FlSpeakCore.xcframework
test -s ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
bash ios/fetch-webrtc.sh --xcframework
(cd ios && xcodegen generate)

