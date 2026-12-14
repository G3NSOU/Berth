// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Berth",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Berth",
            path: "Sources/Berth",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
