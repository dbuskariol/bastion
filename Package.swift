// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "Bastion",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "bastion", targets: ["bastion"]),
        .executable(name: "BastionMenuBar", targets: ["BastionMenuBar"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", .upToNextMajor(from: "2.9.1"))
    ],
    targets: [
        .target(name: "BastionIdentifiers"),
        .target(
            name: "BastionCore",
            dependencies: ["BastionIdentifiers"]
        ),
        .executableTarget(
            name: "bastion",
            dependencies: ["BastionIdentifiers", "BastionCore"]
        ),
        .executableTarget(
            name: "BastionMenuBar",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                "BastionIdentifiers",
                "BastionCore"
            ]
        ),
        .testTarget(
            name: "BastionCoreTests",
            dependencies: ["BastionCore", "BastionIdentifiers"],
            resources: [.copy("Fixtures")]
        )
    ]
)
