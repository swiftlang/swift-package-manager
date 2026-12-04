// swift-tools-version: 5.9
import PackageDescription

// Stand-in for a client that is still on grpc-swift 1.x (product `GRPC`).
let package = Package(
    name: "cas-grpc1",
    products: [.library(name: "CASGrpc1", targets: ["CASGrpc1"])],
    dependencies: [
        .package(url: "https://github.com/grpc/grpc-swift.git", "1.0.0"..<"2.0.0"),
    ],
    targets: [
        .target(name: "CASGrpc1", dependencies: [.product(name: "GRPC", package: "grpc-swift")]),
    ]
)
