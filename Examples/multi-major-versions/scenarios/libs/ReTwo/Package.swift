// swift-tools-version: 5.9
import PackageDescription

// Like LibTwo (pinned to Shared 2.x) but it RE-EXPORTS Shared, so its clients see Shared's symbols without
// importing Shared themselves.
let package = Package(
    name: "ReTwo",
    products: [
        .library(name: "ReTwo", targets: ["ReTwo"]),
    ],
    dependencies: [
        .package(url: "file:///tmp/multi-major-fixtures/Shared", "2.0.0"..<"3.0.0"),
    ],
    targets: [
        .target(name: "ReTwo", dependencies: [.product(name: "Shared", package: "Shared")]),
    ]
)
