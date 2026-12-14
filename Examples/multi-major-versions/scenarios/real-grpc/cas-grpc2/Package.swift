// swift-tools-version: 5.9
import PackageDescription

// Stand-in for a client on the grpc-swift 2.x line (product `GRPCCore`), published locally as 2.0.0 of the SAME URL.
let package = Package(
    name: "cas-grpc2",
    platforms: [.macOS("15.0")],  // GRPCCore (grpc-swift 2.x) requires macOS 15
    products: [.library(name: "CASGrpc2", targets: ["CASGrpc2"])],
    dependencies: [
        .package(url: "https://github.com/grpc/grpc-swift.git", "2.0.0"..<"3.0.0"),
    ],
    targets: [
        .target(name: "CASGrpc2", dependencies: [.product(name: "GRPCCore", package: "grpc-swift")]),
    ]
)
