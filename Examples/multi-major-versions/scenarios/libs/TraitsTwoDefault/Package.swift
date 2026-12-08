// swift-tools-version: 6.1
import PackageDescription

// SharedT 2.x with no trait request, i.e. its default traits.
let package = Package(
    name: "TraitsTwoDefault",
    products: [
        .library(name: "TraitsTwoDefault", targets: ["TraitsTwoDefault"]),
    ],
    dependencies: [
        .package(url: "file:///tmp/multi-major-fixtures/SharedT", "2.0.0"..<"3.0.0"),
    ],
    targets: [
        .target(name: "TraitsTwoDefault", dependencies: [.product(name: "SharedT", package: "SharedT")]),
    ]
)
