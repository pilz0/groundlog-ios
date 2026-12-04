// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "GroundlogCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "GroundlogCore", type: .static, targets: ["GroundlogCore"])],
    targets: [
        .target(name: "GroundlogCore"),
        .testTarget(name: "GroundlogCoreTests", dependencies: ["GroundlogCore"])
    ]
)
