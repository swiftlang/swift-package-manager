// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "mid23",
    products: [.library(name: "Mid23", targets: ["Mid23"])],
    dependencies: [
        .package(path: "../../libs/LibTwo"),
        .package(path: "../../libs/LibThree"),
    ],
    targets: [
        .target(name: "Mid23", dependencies: [
            .product(name: "LibTwo", package: "LibTwo"),
            .product(name: "LibThree", package: "LibThree"),
        ]),
    ]
)
