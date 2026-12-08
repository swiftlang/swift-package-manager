// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "mid12",
    products: [.library(name: "Mid12", targets: ["Mid12"])],
    dependencies: [
        .package(path: "../../libs/LibOne"),
        .package(path: "../../libs/LibTwo"),
    ],
    targets: [
        .target(name: "Mid12", dependencies: [
            .product(name: "LibOne", package: "LibOne"),
            .product(name: "LibTwo", package: "LibTwo"),
        ]),
    ]
)
