// swift-tools-version: 5.9
import PackageDescription

// Like LibOne (pinned to Shared 1.x) but it RE-EXPORTS Shared, so its clients see Shared's symbols without
// importing Shared themselves.
let package = Package(
    name: "ReOne",
    products: [
        .library(name: "ReOne", targets: ["ReOne"]),
    ],
    dependencies: [
        .package(url: "file:///tmp/multi-major-fixtures/Shared", "1.0.0"..<"2.0.0"),
    ],
    targets: [
        .target(name: "ReOne", dependencies: [.product(name: "Shared", package: "Shared")]),
    ]
)
