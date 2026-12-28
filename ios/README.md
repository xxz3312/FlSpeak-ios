# FlSpeak iOS

独立 SwiftUI 客户端，最低 iOS/iPadOS 26。Rust core 与上游共享，使用静态 C ABI XCFramework（无需 Flutter 或 Dart 运行时）。所有 TeamSpeak 协议调用由原有 Session Actor 串行执行，音频帧不跨 FFI。

## 首版功能

- 服务器收藏、编辑和删除；服务器密码使用上游凭据存储
- 真实服务器连接、取消/断开、自动重连、频道树与密码频道
- 频道/服务器/私聊及戳一戳、成员本地音量
- 麦克风/禁听、离开状态、按住发言、AI 降噪、增益、系统音频输出
- iPhone / iPad 原生系统标签栏、深浅色主题、Dynamic Type
- 活跃语音会话后台音频模式、来电中断处理

首版尚未实现原生屏幕共享/WebRTC、频道文件上传下载、频道管理、身份导入导出及丰富的 TS6 消息展示；这些不应视为已实现功能。后台音频、蓝牙路由、钥匙串、设备上的 CPAL 和 DF3 均须实机验证。iOS 不保证空闲客户端永远存活。

## 构建

macOS + Xcode 26 或更高 + Rustup + XcodeGen（brew install xcodegen）：

```sh
bash ios/build-core.sh         # 真机 ARM64
bash ios/build-core.sh --simulator  # 同时构建 Apple Silicon 模拟器
open ios/FlSpeak.xcodeproj
```

使用 Xcode 选择自己的开发者团队及 Bundle ID 签名。GitHub Actions 的 **iOS native** workflow 自动构建未签名 IPA，需自行签名后安装。编译产物不提交到仓库。

Linux/Windows WSL 实验性交叉编译版本请参阅 [LINUX.md](LINUX.md)。其 GitHub Actions 独立于 macOS runner，但必须提供合法授权的 Apple SDK 才能真正编译，不包含模拟器或实机验证。

## 架构与安全

SwiftUI -> JSON C ABI -> SessionHandle -> Session Actor；前端只读取水合快照及调用会话命令，不绕过协议/权限/加密凭据边界。JSON 快照仅含展示所需字段，不包括服务器密码或私钥。C 字符串由 Rust 分配及释放。前台刷新暂停于后台，Rust 会话按现有浅休眠模式运行。初版不使用 Flutter 生成的桥接代码。

## 验收

真机：连接 TS3/TS6 测试服务器、取消建连、重连、密码频道、私聊/频道消息、双向语音、PTT 松手及后台、蓝牙切换、来电中断、锁屏/解锁、拒绝麦克风权限、重启 App 后收藏与密码恢复；检查是否有输入输出设备错误。未通过上述项目不得标记为稳定版。

遵循上游 AGPL-3.0-only；此客户端不是 TeamSpeak 官方客户端。
