// swift-tools-version: 6.2
// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-filesystem

import PackageDescription

let package = Package(
    name: "spfk-filesystem",
    defaultLocalization: "en",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(
            name: "SPFKFileSystem",
            targets: ["SPFKFileSystem"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/ryanfrancesconi/spfk-base", from: "1.2.2"),
        .package(url: "https://github.com/ryanfrancesconi/spfk-testing", from: "1.1.0"),
        .package(url: "https://github.com/orchetect/swift-extensions", from: "2.0.0"),
        .package(url: "https://github.com/jozefizso/swift-xattr", from: "3.0.1"),
    ],
    targets: [
        .target(
            name: "SPFKFileSystem",
            dependencies: [
                .product(name: "SPFKBase", package: "spfk-base"),
                .product(name: "SwiftExtensions", package: "swift-extensions"),
                .product(name: "XAttr", package: "swift-xattr"),
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "SPFKFileSystemTests",
            dependencies: [
                .targetItem(name: "SPFKFileSystem", condition: nil),
                .product(name: "SPFKTesting", package: "spfk-testing"),
                .product(name: "SPFKBaseTesting", package: "spfk-base"),
            ]
        ),
    ]
)
