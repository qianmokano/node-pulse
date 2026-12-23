// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NodePulse",
    platforms: [
        .macOS("27.0")
    ],
    products: [
        .library(
            name: "NodePulseCore",
            targets: ["NodePulseCore"]
        ),
        .executable(
            name: "NodePulse",
            targets: ["NodePulse"]
        )
    ],
    targets: [
        .target(
            name: "NodePulseCore",
            path: "Sources/NodePulseCore"
        ),
        .executableTarget(
            name: "NodePulse",
            dependencies: ["NodePulseCore"],
            path: "Sources/NodePulseApp"
        ),
        .testTarget(
            name: "NodePulseTests",
            dependencies: ["NodePulse", "NodePulseCore"],
            path: "Tests/NodePulseTests"
        )
    ]
)
