# Linux iOS cross-compilation (experimental)

This route is independent of Xcode/macOS runners. The existing Xcode project is unchanged.
It uses SwiftPM and xtool 1.27.0 with Swift 6.4, Rust's arm64 iOS target, and an iPhoneOS SDK extracted from your authorized Xcode 27.1 download. SwiftUI and iOS frameworks are proprietary and not included in this repository.

## GitHub Actions

1. Download Xcode 27.1 from https://developer.apple.com/download/all/?q=Xcode after signing in and reviewing Apple's applicable license.
2. **Only if your license permits the selected CI environment**, make the XIP accessible through authorized private storage with a short-lived HTTPS URL. Never commit or publish the Xcode/SDK files, or share an Apple ID/password. Do not use a public SDK mirror.
3. In this repository's Settings → Secrets and variables → Actions, create `IOS_XCODE_XIP_URL` containing the private HTTPS URL. Optionally create `IOS_XCODE_XIP_SHA256` with your verified SHA-256 digest.
4. Run **iOS Linux (experimental)** from Actions. An unsigned arm64 IPA will be uploaded only if both Rust and SwiftUI actually compile and the Mach-O and ZIP checks succeed. Without the secret the build deliberately fails with a clear SDK error; the separate Swift syntax/manifest/plist checks still run.

No Apple account is required by xtool for SDK-only installation and unsigned builds. No Apple SDK is uploaded or cached by this workflow. Apple licensing restrictions still apply; use a native Mac if the selected environment is not permitted.

## Local Linux runner

Install Swift 6.4, xtool 1.27.0, rustup, clang, LLVM, ImageMagick, zip and unzip.
Use a locally authorized SDK download and enough disk for extraction and compilation:

```bash
xtool sdk install --slim /path/to/Xcode.xip
bash ios/build-linux.sh --preflight
bash ios/build-linux.sh
```

The output is `ios/build/FlSpeak-iOS-Linux-unsigned.ipa`. It is not developer-signed, requires signing before installation, and does not constitute device or simulator testing. The icon is packed as standalone PNGs instead of the Xcode asset catalog; UI behavior, icon rendering, and signing still require device validation. macOS/Xcode remains the supported fallback.
