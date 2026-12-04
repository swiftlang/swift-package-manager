// swift-tools-version: 6.1
import PackageDescription

// SharedT 2.x, explicitly enabling its 'Tracing' trait (a trait 1.x does not declare).
let package = Package(
    name: "TraitsTwoTracing",
    products: [
        .library(name: "TraitsTwoTracing", targets: ["TraitsTwoTracing"]),
    ],
    dependencies: [
        .package(url: "file:///tmp/multi-major-fixtures/SharedT", "2.0.0"..<"3.0.0", traits: ["Tracing"]),
    ],
    targets: [
        .target(name: "TraitsTwoTracing", dependencies: [.product(name: "SharedT", package: "SharedT")]),
    ]
)
