// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Enma",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "EnmaCore"),
        .executableTarget(name: "Enma", dependencies: ["EnmaCore"]),
        .testTarget(name: "EnmaTests", dependencies: ["Enma", "EnmaCore"]),
        .testTarget(name: "EnmaCoreTests", dependencies: ["EnmaCore"]),
    ]
)
