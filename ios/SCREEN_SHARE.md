# iOS 主动屏幕共享（实验性）

所有 IPA 使用系统 WebKit 观看 TS6 共享，并包含原生 WebRTC 发布端与 Rust 会话中的 TS6 发布信令桥接。iOS 27 及以上使用 ScreenCaptureKit 在主 App 内采集屏幕，不再使用 ReplayKit 广播扩展、App Group 或 JPEG 文件交接。iOS 26 保留观看共享及现有其他功能。

## 构建

在 GitHub Actions 运行 **iOS Linux (experimental)** 或 **iOS native**；也可在已经配置好合法 iOS 27 SDK 的 Linux 环境运行：

```bash
bash ios/build-linux.sh
```

完整构建从 stasel/WebRTC 的 M154 发布下载预编译 XCFramework，校验固定 SHA-256，仅打包 iOS 设备 arm64 切片。不会附带其他平台切片或 Xcode SDK。macOS 构建需 Xcode 27 或更新版本。两种构建均检查主程序弱链接 ScreenCaptureKit、保留 iOS 26 部署目标且不包含任何 .appex。

## 自行签名

不提供证书、描述文件或签名。只需正确签名主 App（`top.zzyzen.flspeak`）及嵌入的 WebRTC.framework，无需为广播扩展创建描述文件或启用 App Group。仍需由签名工具正确处理嵌入框架及有效的开发者签名。

## 使用

连接支持 TS6 屏幕共享的服务器 → 频道页「共享 iPhone 屏幕」→ 在系统选择器中授权。服务器不支持时显示提示。收到第一帧后才向服务器注册共享；支持停止、多个观众（上限四个）和按观众独立 SDP / ICE。

系统提供的 CVPixelBuffer 直接交给 WebRTC，最长边目标 1280 像素，发送最高约 10 FPS、2 Mbps；不再将画面写入磁盘。共享为纯视频，不采集麦克风或系统声音。切换频道、断线、手动停止或系统终止采集时结束共享。

仍需真机验证自签安装、系统授权、后台采集、屏幕方向变化、TS6 SDP/ICE 互操作及实际功耗。系统屏幕采集与受保护内容限制仍适用；不保证系统挂起时持续推流。
