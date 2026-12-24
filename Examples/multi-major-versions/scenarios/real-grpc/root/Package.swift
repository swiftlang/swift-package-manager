// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "root",
    platforms: [.macOS("15.0")],  // its dependency cas-grpc2 uses GRPCCore, which requires macOS 15
    dependencies: [
        .package(url: "https://example.test/mini/cas-grpc1.git", "1.0.0"..<"2.0.0"),
        .package(url: "https://example.test/mini/cas-grpc2.git", "1.0.0"..<"2.0.0"),
    ],
    targets: [
        .executableTarget(name: "root", dependencies: [
            .product(name: "CASGrpc1", package: "cas-grpc1"),
            .product(name: "CASGrpc2", package: "cas-grpc2"),
        ]),
    ]
)
