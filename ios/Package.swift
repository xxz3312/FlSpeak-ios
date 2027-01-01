// swift-tools-version: 6.0
import PackageDescription
import Foundation

let coreDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("build/linux-target/aarch64-apple-ios/release")
    .path

// Optional native publisher: Linux supplies the verified device framework.
let enablePublisher = ProcessInfo.processInfo.environment["FLS_NATIVE_WEBRTC"] == "1"
let frameworkDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("build/webrtc-device").path
let nativeSwift: [SwiftSetting] = enablePublisher ? [.define("FLS_NATIVE_WEBRTC"), .unsafeFlags(["-F", frameworkDir])] : []
let nativeLink: [LinkerSetting] = enablePublisher ? [
    .unsafeFlags(["-F", frameworkDir, "-Xlinker", "-rpath", "-Xlinker", "@executable_path/Frameworks"]),
    .linkedFramework("WebRTC"), .linkedFramework("CoreImage"), .linkedFramework("CoreVideo"),
    .linkedFramework("ReplayKit")
] : []
let extraProducts: [Product] = enablePublisher ? [.executable(name: "FlSpeakBroadcast", targets: ["FlSpeakBroadcast"])] : []
let extraTargets: [Target] = enablePublisher ? [
    .executableTarget(name: "FlSpeakBroadcast", path: "Broadcast",
        exclude: ["Info.plist", "AppGroup.entitlements"],
        swiftSettings: [.unsafeFlags(["-application-extension"])],
        linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("ReplayKit"), .linkedFramework("UIKit"),
            .linkedFramework("CoreImage"), .linkedFramework("ImageIO"),
            .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])])
] : []

let package = Package(
    name: "FlSpeak",
    platforms: [.iOS("26.0")],
    products: [.executable(name: "FlSpeak", targets: ["FlSpeak"])] + extraProducts,
    targets: [
        .systemLibrary(name: "FlSpeakCore", path: "bridge/include"),
        .executableTarget(
            name: "FlSpeak",
            dependencies: ["FlSpeakCore"],
            path: "App",
            exclude: ["Info.plist", "Assets.xcassets"],
            swiftSettings: nativeSwift,
            linkerSettings: [
                .unsafeFlags(["-L", coreDirectory]),
                .linkedLibrary("flspeak_ios"),
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
                .linkedFramework("Security"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("CoreML"),
                .linkedFramework("WebKit"),
            ] + nativeLink
        ),
    ] + extraTargets,
    swiftLanguageModes: [.v5]
)

