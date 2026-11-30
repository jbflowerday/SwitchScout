// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SwitchScout",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CPcap", path: "Sources/CPcap"),
        .executableTarget(
            name: "SwitchScout",
            dependencies: ["CPcap"],
            path: "Sources/SwitchScout"
        ),
        .testTarget(
            name: "SwitchScoutTests",
            dependencies: ["SwitchScout"],
            path: "Tests/SwitchScoutTests"
        ),
    ]
)
