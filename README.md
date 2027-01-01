<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png">
  <img alt="FlSpeak" src="ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128">
</picture>

# FlSpeak

[English](README.md) | [中文](README.zh.md)

<!-- prettier-ignore-start -->
<!-- markdownlint-disable-next-line MD036 -->
_An open-source TeamSpeak client for iOS / iPadOS, based on [FlSpeak](https://github.com/Dr1mH4X/FlSpeak)._
<!-- prettier-ignore-end -->

  <a href="https://github.com/xxz3312/FlSpeak-ios/releases">
    <img src="https://img.shields.io/github/v/release/xxz3312/FlSpeak-ios?style=for-the-badge&color=blue&label=Latest%20Release" alt="FlSpeak Latest Release">
  </a>

  <img src="https://img.shields.io/badge/Platform-iOS%20%2F%20iPadOS-purple?style=for-the-badge" alt="Supported Platforms">

  <a href="https://github.com/xxz3312/FlSpeak-ios/blob/main/LICENSE">
    <img src="https://img.shields.io/badge/AGPL--3.0-red?style=for-the-badge" alt="License">
  </a>
  <img src="https://img.shields.io/badge/TeamSpeak-2580C3?style=for-the-badge&logo=teamspeak&logoColor=white" alt="TeamSpeak Support">

  <a href="https://t.me/+6SV537naGlg2NmRl">
    <img src="https://img.shields.io/badge/Telegram-OpenTeamSpeak-26A5E4?style=for-the-badge&logo=telegram&logoColor=white" alt="OpenTeamSpeak Telegram Group">
  </a>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="website/public/readme-preview-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="website/public/readme-preview-light.png">
  <img alt="Upstream FlSpeak preview (not iOS screenshots)" src="website/public/readme-preview-light.png" width="90%">
</picture>

_Upstream FlSpeak preview (not iOS screenshots)_

Powered by [tsclient-rs](https://github.com/Dr1mH4X/tsclient-rs) · Native [SwiftUI](https://developer.apple.com/xcode/swiftui/) UI · Supports [OpenProtocol](https://github.com/Dr1mH4X/tsclient-rs/blob/master/docs/open-protocol.md)

</div>

## Quick Start

### Download

| Platform | Download |
| :--- | :--- |
| **iOS / iPadOS 26.0+ (ARM64)** | [Download IPA](https://github.com/xxz3312/FlSpeak-ios/releases/latest) |

**Only unsigned IPAs are provided. No signing, signing certificates or signing services are offered. Sign the IPA yourself before installing.**

See [GitHub Releases](https://github.com/xxz3312/FlSpeak-ios/releases) for release notes and versions. For Windows, macOS, Android and other platforms, use [upstream FlSpeak](https://github.com/Dr1mH4X/FlSpeak/releases).

### Features

- Native SwiftUI for iPhone and iPad, light and dark UI, and app-icon appearance variants.
- Saved servers, default channels, per-server identities, password-protected channels, automatic reconnection, channel trees and custom channel icons.
- Identity creation, activation, renaming and deletion; server privilege-key redemption; channel descriptions and live network statistics.
- Real-time voice, push-to-talk, mute, deafen, persistent local member audio settings, microphone loopback testing, channel/server chat, private messages and search within loaded chat history.
- DeepFilterNet3 real-time AI noise suppression via Core ML, with a CPU and Neural Engine compute policy and CPU fallback; actual hardware scheduling is determined by Core ML.
- Shared upstream Rust protocol and audio core, with no Flutter / Dart runtime.

- Channel file browsing, upload/download, directory creation, rename and deletion; permission-aware member group management and kicking; TS3 INI identity import/export; channel creation, name/description editing and non-forced deletion; Markdown chat with headings, quotes, code blocks, lists, tables, collapsible details, spoilers, inline formatting and channel images.
- Experimental TS6 screen-share viewer using system WebKit WebRTC (no bundled runtime). An optional full Linux build adds native WebRTC and a ReplayKit system broadcast extension (video only; requires App Group signing). [Screen sharing guide](ios/SCREEN_SHARE.md). Microphone testing also works while disconnected.

The iOS client is still in development. Official myTeamSpeak attachment transfer and advanced rich media such as math and Mermaid remain unsupported. Optional iOS screen publishing is experimental and has not yet been compiled or tested on a device. Channel image sending uses the current channel's server file area; external images require explicit confirmation. The new channel management, identity export and image features, as well as file transfer and screen viewing, require compilation and real-device interoperability testing. New icon appearance behavior still requires device testing.

### Build

- **Linux / WSL (experimental)**: Swift 6.4 + xtool + Rust and your own authorized slim iOS SDK. [Build guide](ios/LINUX.md)
- **macOS**: Xcode + Rust + XcodeGen. [iOS build and architecture](ios/README.md)
- **Upstream sync**: [Daily integration and Linux build](.github/workflows/upstream-sync.yml). Main advances only after a successful candidate build.
- **AI noise suppression**: [Core ML implementation](ios/COREML.md)

## Contributing

Everything starts somewhere—why not right here. See [CONTRIBUTING.md](.github/CONTRIBUTING.md) for the full workflow and commit guidelines.

## Community

- [OpenTeamSpeak Telegram Group](https://t.me/+6SV537naGlg2NmRl)

## License & Disclaimer

This project is licensed under the **AGPL-3.0-only** license. See [LICENSE](LICENSE) for details.

> FlSpeak is an independent, unofficial open-source client and is not affiliated with, endorsed by, or associated with TeamSpeak Systems GmbH. It does not integrate myTeamSpeak accounts or cloud services. "TeamSpeak" is a registered trademark of its respective owner.
