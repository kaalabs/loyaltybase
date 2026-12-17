// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "LoyaltyBase",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "LoyaltyBaseCore", targets: ["LoyaltyBaseCore"]),
        .executable(name: "LoyaltyBase", targets: ["LoyaltyBase"]),
    ],
    traits: [
        .trait(
            name: "RemoteAccess",
            description: "Include built-in Tailscale remote access server, iOS pairing UI, and menu bar extra."
        ),
        .default(enabledTraits: []),
    ],
    targets: [
        .target(name: "LoyaltyBaseCore"),
        .target(
            name: "LoyaltyBaseServer",
            dependencies: ["LoyaltyBaseCore"]
        ),
        .executableTarget(
            name: "LoyaltyBase",
            dependencies: [
                "LoyaltyBaseCore",
                .target(name: "LoyaltyBaseServer", condition: .when(traits: ["RemoteAccess"])),
            ]
        ),
        .testTarget(
            name: "LoyaltyBaseTests",
            dependencies: ["LoyaltyBaseCore", "LoyaltyBaseServer"],
            resources: [.process("Fixtures")]
        ),
    ]
)
