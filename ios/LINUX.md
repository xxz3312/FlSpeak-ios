# Linux iOS cross-compilation (experimental)

This route is independent of Xcode/macOS runners. The existing Xcode project is unchanged. It uses SwiftPM and xtool 1.27.0 with Swift 6.4, Rust's arm64 iOS target, and an iPhoneOS SDK extracted from your authorized Xcode 27.1 download. SwiftUI and iOS frameworks are proprietary and not included in this repository.

## Recommended: prebuilt slim xtool SDK

Use an authorized Xcode 27.1 XIP or existing Xcode.app. Downloading Xcode is free with an Apple Account: https://developer.apple.com/download/all/?q=Xcode. On a machine with xtool **1.27.0** installed, create a slim SDK targeting the GitHub-hosted x86_64 Linux runner, even if the preparation machine is ARM64:

```bash
mkdir -p sdk
xtool sdk build --arch x86_64 /path/to/Xcode.xip ./sdk
# A path to Xcode.app also works instead of the XIP.
tar -C sdk -czf darwin.xtoolsdk.tar.gz darwin.xtoolsdk
sha256sum darwin.xtoolsdk.tar.gz
```

On macOS use `shasum -a 256 darwin.xtoolsdk.tar.gz` instead of `sha256sum`.

1. **Only if your license permits the selected CI environment**, put `darwin.xtoolsdk.tar.gz` in authorized private storage and create a short-lived HTTPS download URL. Never commit or publish the SDK archive or share Apple Account credentials.
2. In the fork's Settings → Secrets and variables → Actions, add `IOS_XTOOL_SDK_URL` (the private HTTPS URL) and `IOS_XTOOL_SDK_SHA256` (the 64-character digest of this exact archive).
3. Run **iOS Linux (experimental)**. The runner verifies the digest, extracts the archive, checks the Linux linker architecture and registers the SDK with xtool. No full Xcode extraction happens on the runner.

If both inputs are configured, the prepared SDK takes precedence. If the prepared SDK is invalid, the build fails instead of silently downloading a full XIP. An unsigned ARM64 IPA is uploaded only if Rust and SwiftUI actually compile and the executable and archive checks pass.

## Fallback: Xcode XIP

If you cannot prepare the SDK locally but have an authorized XIP, create `IOS_XCODE_XIP_URL` with a private HTTPS URL and optionally `IOS_XCODE_XIP_SHA256`. Leave `IOS_XTOOL_SDK_URL` unset. The runner then installs the SDK via `xtool sdk install --slim`.

Without either URL the build reports an explicit missing-SDK error; the separate Swift syntax/manifest/plist checks still run. No Apple account is required by xtool for SDK-only installation and unsigned builds. No Apple SDK is uploaded or cached by this workflow. Apple licensing restrictions still apply; use a native Mac if the selected environment is not permitted.

## Local Linux runner

Install Swift 6.4, xtool 1.27.0, rustup, clang, LLVM, ImageMagick, zip and unzip. Use a locally authorized SDK download and enough disk for extraction and compilation:

```bash
# If the directory has already been extracted:
xtool sdk install /path/to/darwin.xtoolsdk
# Or create/install a slim SDK directly from the original XIP:
# xtool sdk install --slim /path/to/Xcode.xip
bash ios/build-linux.sh --preflight
bash ios/build-linux.sh
```

The output is `ios/build/FlSpeak-iOS-v<version>-unsigned.ipa`. It is not developer-signed, requires signing before installation, and does not constitute device or simulator testing. The light, dark and tinted app icons are compiled into `Assets.car` with a pinned open-source asset compiler, and the generated icon metadata is merged into the app's Info.plist. The build verifies the appearance renditions and icon registration; actual rendering and switching still require device validation. macOS/Xcode remains the supported fallback. Prebuilt unsigned IPAs are available from [GitHub Releases](https://github.com/xxz3312/FlSpeak-ios/releases/latest); no signing, certificates or signing service are provided.

## Optional screen publishing

Set `FLS_NATIVE_WEBRTC=1` or enable the `native_screen_share` workflow input to build the experimental ReplayKit-enabled IPA. See [screen sharing and signing](SCREEN_SHARE.md). Default builds remain lightweight and receive-only.
