// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LineaServer",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/vapor/vapor.git", exact: "4.122.4"),
        // Already pulled in by Vapor; named here to sign APNs tokens.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0")
    ],
    targets: [
        .executableTarget(name: "LineaServer", dependencies: [
            .product(name: "Vapor", package: "vapor"),
            .product(name: "Crypto", package: "swift-crypto")
        ]),
        .testTarget(name: "LineaServerTests", dependencies: [
            "LineaServer", .product(name: "VaporTesting", package: "vapor")
        ])
    ]
)
