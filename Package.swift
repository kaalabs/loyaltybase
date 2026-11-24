// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LoyaltyBase",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "LoyaltyBaseCore"),
        .testTarget(
            name: "LoyaltyBaseTests",
            dependencies: ["LoyaltyBaseCore"],
            resources: [.process("Fixtures")]
        )
    ]
)
