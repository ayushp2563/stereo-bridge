// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StereoBridge",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "StereoBridge", targets: ["StereoBridgeApp"])],
    targets: [
        .target(name: "StereoBridgeCore"),
        .executableTarget(name: "StereoBridgeApp", dependencies: ["StereoBridgeCore"]),
        .testTarget(name: "StereoBridgeCoreTests", dependencies: ["StereoBridgeCore"])
    ]
)
