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
_基于 [FlSpeak](https://github.com/Dr1mH4X/FlSpeak) 的开源 TeamSpeak 客户端，专为 iOS / iPadOS 打造。_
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
    <img src="https://img.shields.io/badge/Telegram-OpenTeamSpeak-26A5E4?style=for-the-badge&logo=telegram&logoColor=white" alt="OpenTeamSpeak Telegram 群组">
  </a>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="website/public/readme-preview-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="website/public/readme-preview-light.png">
  <img alt="上游 FlSpeak 界面预览（非 iOS 实机）" src="website/public/readme-preview-light.png" width="90%">
</picture>

_上游 FlSpeak 界面预览（非 iOS 实机截图）_

由 [tsclient-rs](https://github.com/Dr1mH4X/tsclient-rs) 驱动 · 原生 [SwiftUI](https://developer.apple.com/xcode/swiftui/) 界面 · 已接入 [OpenProtocol](https://github.com/Dr1mH4X/tsclient-rs/blob/master/docs/open-protocol.md)

</div>

## 快速开始

### 下载

| 平台 | 下载 |
| :--- | :--- |
| **iOS / iPadOS 26.0+ (ARM64)** | [下载 IPA](https://github.com/xxz3312/FlSpeak-ios/releases/latest) |

**本项目仅提供未签名 IPA，不提供签名、签名证书或签名服务。请自行签名后安装。**

历史版本与更新说明请前往 [GitHub Releases](https://github.com/xxz3312/FlSpeak-ios/releases)。Windows、macOS、Android 等平台请使用 [上游 FlSpeak](https://github.com/Dr1mH4X/FlSpeak/releases)。

### 功能

- 原生 SwiftUI 界面，支持 iPhone、iPad、深浅色模式及系统着色应用图标。
- 服务器收藏、默认频道、服务器绑定身份、自动重连、频道树、密码频道及自定义频道图标。
- 身份创建、切换、重命名及删除，服务器权限密钥、频道描述与实时网络质量。
- 实时语音、按住发言、静音、禁听、成员音量与静音记忆、麦克风回环测试、频道聊天、服务器聊天、私聊及已加载聊天记录搜索。
- DeepFilterNet3 实时 AI 降噪，基于 Core ML，使用 CPU 与 Neural Engine 计算策略，并支持 CPU 回退；实际硬件调度由 Core ML 决定。
- 共享上游 Rust 协议和音频核心，无需 Flutter / Dart 运行时。

- 频道文件浏览、上传下载、新建目录、重命名及删除，按权限管理成员组和移出成员，TS3 INI 身份导入导出，频道创建、名称及描述编辑、非强制删除，以及 Markdown 聊天（标题、引用、代码块、列表、表格、折叠详情、剧透、内联格式与频道图片）。
- 实验性 TS6 屏幕共享观看功能，使用系统 WebKit WebRTC（无需额外打包 WebRTC 库）；可选择含原生 WebRTC 与 ReplayKit 广播扩展的完整构建，主动共享系统屏幕（纯视频，需 App Group 自签授权）。[屏幕共享说明](ios/SCREEN_SHARE.md)；麦克风测试支持离线回环。

当前仍处于开发阶段，myTeamSpeak 官方附件传输、数学公式及 Mermaid 等高级富媒体渲染仍未实现。主动共享目前为可选实验实现，尚未完成编译与真机联调。频道图片使用当前服务器频道文件区，外部图片需手动确认加载。新增频道管理、身份导出、聊天图片，以及既有共享观看等功能仍需编译和实机验证。

### 编译

- **Linux / WSL（实验性）**：Swift 6.4 + xtool + Rust，使用自行合法获取的精简 iOS SDK。[编译说明](ios/LINUX.md)
- **macOS**：Xcode + Rust + XcodeGen。[iOS 构建与架构说明](ios/README.md)
- **AI 降噪**：[Core ML 技术说明](ios/COREML.md)

## 参与贡献

万事起头，不妨就从这里开始。完整流程与提交规范请查看 [CONTRIBUTING.zh.md](.github/CONTRIBUTING.zh.md)。

## 社区

- [OpenTeamSpeak 社区](https://t.me/+6SV537naGlg2NmRl)

## 许可证与免责声明

本项目采用 **AGPL-3.0-only** 开源许可证，详情参阅 [LICENSE](LICENSE)。

> FlSpeak 是独立开源的第三方客户端，与 TeamSpeak Systems GmbH 无隶属或关联关系，不集成 myTeamSpeak 账号与云服务。"TeamSpeak" 与相关商标归其权利人所有。
