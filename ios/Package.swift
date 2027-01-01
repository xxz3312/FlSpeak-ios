// swift-tools-version: 6.0
import PackageDescription
import Foundation

let coreDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("build/linux-target/aarch64-apple-ios/release")
    .path

let package = Package(
    name: "FlSpeak",
    platforms: [.iOS("26.0")],
    products: [.executable(name: "FlSpeak", targets: ["FlSpeak"])],
    targets: [
        .systemLibrary(name: "FlSpeakCore", path: "bridge/include"),
        .executableTarget(
            name: "FlSpeak",
            dependencies: ["FlSpeakCore"],
            path: "App",
            exclude: ["Info.plist", "Assets.xcassets"],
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
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)

