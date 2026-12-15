// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ShiTie",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ShiTieCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "ShiTie", dependencies: ["ShiTieCore"]),
        .testTarget(name: "ShiTieCoreTests", dependencies: ["ShiTieCore"]),
    ]
)
