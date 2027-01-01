# iOS 主动屏幕共享（实验性）

普通 IPA 继续使用系统 WebKit 观看 TS6 共享，不附带额外的 WebRTC 二进制或广播扩展。完整 Linux 构建包含独立的 ReplayKit Broadcast Upload Extension、App Group 内有界单帧交接、原生 WebRTC 发布端，以及 Rust 会话中的 TS6 发布信令桥接。

## 构建

在 GitHub Actions 的 **iOS Linux (experimental)** 手动运行时启用 `native_screen_share`。也可在已经配置好合法 xtool SDK 的 Linux 环境运行：

```sh
FLS_NATIVE_WEBRTC=1 bash ios/build-linux.sh
```

- 完整产物：`FlSpeak-iOS-v<版本>-screen-share-unsigned.ipa`
- 精简产物：`FlSpeak-iOS-v<版本>-unsigned.ipa`

完整构建从 stasel/WebRTC 的 M154 发布下载预编译 XCFramework，校验固定 SHA-256，仅打包 iOS 设备 arm64 切片。不会附带其他平台切片或 Xcode SDK。Mac XcodeGen 构建暂保持精简模式。

## 自签要求

不提供证书、描述文件或签名。完整 IPA 必须同时正确签名主 App、嵌入的 WebRTC.framework 和广播扩展。主 App (`top.zzyzen.flspeak`) 与扩展 (`top.zzyzen.flspeak.broadcast`) 的描述文件必须允许同一个 App Group：

```
group.top.zzyzen.flspeak.screen
```

可参考 [AppGroup.entitlements](Broadcast/AppGroup.entitlements)。不能授权 App Group 或不支持签名扩展的工具只能安装精简版，不能通过仅修改 plist 伪造授权。若重新分配 Bundle ID 或 App Group，需要同步修改扩展标识和两端 group 常量后重新构建。

## 使用与边界

连接支持 TS6 屏幕共享的服务器 → 频道页「共享 iPhone 屏幕」→ 点击系统广播按钮 → 确认开始广播。仅在收到第一帧后才向服务器注册共享；支持停止、多个观众（上限四个）和按观众独立 SDP / ICE。广播扩展只采集视频，丢弃麦克风和系统声音。主 App 负责 WebRTC 及 TS6 信令，扩展不访问网络。切频道、断线、手动停止或心跳失效会结束共享。扩展到主 App 的交接为最长边 1280、最高约 10 FPS 的单张 JPEG 覆盖文件，不积累录像。

**尚未经过编译或真机联调。** 需验证 Linux SwiftPM 的扩展入口链接、完整 IPA 签名和安装、系统广播、主 App 后台存活、iOS 与桌面 TS6 的 SDP/ICE 互操作以及 CPU/内存/耗电。若系统暂停主 App，扩展会在心跳超时后停止；不承诺在系统挂起时继续推流。演示、受保护画面或系统禁止采集的场景受 iOS 限制。共享音频暂未实现。
