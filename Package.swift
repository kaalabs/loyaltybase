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
        .target(
            name: "LoyaltyBaseServer",
            dependencies: ["LoyaltyBaseCore"]
        ),
        .executableTarget(
            name: "LoyaltyBase",
            dependencies: ["LoyaltyBaseCore", "LoyaltyBaseServer"]
        ),
        .testTarget(
            name: "LoyaltyBaseTests",
            dependencies: ["LoyaltyBaseCore", "LoyaltyBaseServer"],
            resources: [.process("Fixtures")]
        )
    ]
)
