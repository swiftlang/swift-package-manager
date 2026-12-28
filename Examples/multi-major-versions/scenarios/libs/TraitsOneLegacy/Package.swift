// swift-tools-version: 6.1
import PackageDescription

// SharedT 1.x, explicitly enabling its 'Legacy' trait (a trait 2.x does not declare).
let package = Package(
    name: "TraitsOneLegacy",
    products: [
        .library(name: "TraitsOneLegacy", targets: ["TraitsOneLegacy"]),
    ],
    dependencies: [
        .package(url: "file:///tmp/multi-major-fixtures/SharedT", "1.0.0"..<"2.0.0", traits: ["Legacy"]),
    ],
    targets: [
        .target(name: "TraitsOneLegacy", dependencies: [.product(name: "SharedT", package: "SharedT")]),
    ]
)
