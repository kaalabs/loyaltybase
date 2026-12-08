// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LoyaltyBase",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "LoyaltyBaseCore", targets: ["LoyaltyBaseCore"]),
        .executable(name: "LoyaltyBase", targets: ["LoyaltyBase"]),
    ],
    targets: [
        .target(name: "LoyaltyBaseCore"),
        .executableTarget(
            name: "LoyaltyBase",
            dependencies: ["LoyaltyBaseCore"]
        ),
        .testTarget(
            name: "LoyaltyBaseTests",
            dependencies: ["LoyaltyBaseCore"],
            resources: [.process("Fixtures")]
        )
    ]
)
