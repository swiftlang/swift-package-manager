// swift-tools-version:6.5
import PackageDescription

let package = Package(
    name: "consumer-transitive",
    dependencies: [
        .package(path: "../consumer"),
    ],
    targets: [
        .executableTarget(
            name: "MyTransitiveApp",
            dependencies: [
                .product(name: "MyLib", package: "consumer"),
            ],
        ),
    ]
)
