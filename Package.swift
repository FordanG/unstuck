// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Unstuck",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "UnstuckCore"),
        .executableTarget(name: "Unstuck", dependencies: ["UnstuckCore"]),
        .testTarget(name: "UnstuckCoreTests", dependencies: ["UnstuckCore"]),
    ]
)
