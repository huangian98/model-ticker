// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GatewayQuoter",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "GatewayQuoter"),
        .testTarget(name: "GatewayQuoterTests", dependencies: ["GatewayQuoter"])
    ]
)
