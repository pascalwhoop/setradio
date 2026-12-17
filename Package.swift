// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SetRadio",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "SetRadio", path: "Sources/SetRadio")
    ]
)
