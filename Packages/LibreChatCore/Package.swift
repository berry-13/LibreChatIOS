// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "LibreChatCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "LibreChatDomain", targets: ["LibreChatDomain"]),
        .library(name: "LibreChatProtocol", targets: ["LibreChatProtocol"]),
        .library(name: "LibreChatTestSupport", targets: ["LibreChatTestSupport"]),
        .library(name: "DesignKit", targets: ["DesignKit"])
    ],
    dependencies: [
        // Agent action specs may be YAML, as the web's js-yaml accepts.
        .package(url: "https://github.com/jpsim/Yams.git", exact: "5.0.0")
    ],
    targets: [
        .target(name: "LibreChatDomain"),
        .target(
            name: "LibreChatProtocol",
            dependencies: ["LibreChatDomain", .product(name: "Yams", package: "Yams")]
        ),
        .target(
            name: "LibreChatTestSupport",
            dependencies: ["LibreChatDomain", "LibreChatProtocol"]
        ),
        .target(name: "DesignKit"),
        .testTarget(
            name: "LibreChatProtocolTests",
            dependencies: ["LibreChatDomain", "LibreChatProtocol", "LibreChatTestSupport", "DesignKit"]
        )
    ]
)
