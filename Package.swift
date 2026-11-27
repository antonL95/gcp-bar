// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GCPBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "GCPBarCore", targets: ["GCPBarCore"]),
        .executable(name: "GCPBar", targets: ["GCPBar"])
    ],
    targets: [
        .target(
            name: "GCPBarCore",
            path: "Sources/GCPBarCore"
        ),
        .executableTarget(
            name: "GCPBar",
            dependencies: ["GCPBarCore"],
            path: "Sources/GCPBar"
        ),
        .testTarget(
            name: "GCPBarCoreTests",
            dependencies: ["GCPBarCore"],
            path: "Tests/GCPBarCoreTests"
        )
    ]
)
