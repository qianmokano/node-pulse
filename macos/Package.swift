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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1")
    ],
    targets: [
        .target(
            name: "NodePulseCore",
            path: "Sources/NodePulseCore"
        ),
        .executableTarget(
            name: "NodePulse",
            dependencies: [
                "NodePulseCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/NodePulseApp"
        ),
        .testTarget(
            name: "NodePulseTests",
            dependencies: ["NodePulse", "NodePulseCore"],
            path: "Tests/NodePulseTests"
        )
    ]
)
