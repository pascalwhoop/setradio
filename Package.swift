// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SetRadio",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "SetRadio", path: "Sources/SetRadio"),
        .testTarget(name: "SetRadioTests", dependencies: ["SetRadio"], path: "Tests/SetRadioTests",
                    resources: [.copy("Fixtures")]),
    ]
)
