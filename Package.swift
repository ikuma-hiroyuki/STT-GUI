// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "STT-GUI",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "STTCore"),
        .executableTarget(name: "STTGUI", dependencies: ["STTCore"]),
        .testTarget(name: "STTCoreTests", dependencies: ["STTCore"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v5]
)
