// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "IrodoriTTS",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "IrodoriTTS", targets: ["IrodoriTTS"]),
        .library(name: "IrodoriTTSV5", targets: ["IrodoriTTSV5"]),
        .executable(name: "irodori", targets: ["IrodoriCLI"]),
    ],
    targets: [
        .target(name: "IrodoriNative", publicHeadersPath: "include",
                cxxSettings: [.define("IRODORI_COREML_ONLY", to: "1")],
                linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("CoreML"),
                                 .linkedFramework("Accelerate")]),
        .target(name: "IrodoriTTS", dependencies: ["IrodoriNative"],
                linkerSettings: [.linkedFramework("AVFoundation")]),
        // Irodori v5 Core ML engine (Small MF and DeNA PDD2), copied from Corvelis/irodori-tts-coreml v0.4.1
        // with a conversation-mode initializer added for QwenTalk.
        .target(name: "IrodoriModelFiles"),
        .target(name: "IrodoriTTSV5", dependencies: ["IrodoriModelFiles"],
                resources: [.copy("PrivacyInfo.xcprivacy")],
                linkerSettings: [.linkedFramework("Accelerate"), .linkedFramework("AVFoundation"),
                                 .linkedFramework("CoreML")]),
        .executableTarget(name: "IrodoriCLI", dependencies: ["IrodoriTTS"]),
        .testTarget(name: "IrodoriTTSTests", dependencies: ["IrodoriTTS"]),
    ],
    cxxLanguageStandard: .cxx17
)
