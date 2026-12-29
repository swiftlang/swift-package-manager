// swift-tools-version: 5.9
import PackageDescription

// Three majors of Shared reached through a diamond:
//   root -> Mid12 -> LibOne (1.x), LibTwo (2.x)
//   root -> Mid23 -> LibTwo (2.x), LibThree (3.x)
//   root -> Shared 1..<4 directly (so the root's own bucket is 3.x)
//
// Predictions: each major is a single copy shared by everyone who needs it. LibTwo is reached through both
// mid packages, so the 2.x registry accumulates entries from both touches, while 1.x and 3.x get one each. The root
// spells its own bucket `Shared` (3.x).
let package = Package(
    name: "three-majors-diamond",
    dependencies: [
        .package(path: "../mid12"),
        .package(path: "../mid23"),
        .package(url: "file:///tmp/multi-major-fixtures/Shared", "1.0.0"..<"4.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "root",
            dependencies: [
                .product(name: "Mid12", package: "mid12"),
                .product(name: "Mid23", package: "mid23"),
                .product(name: "Shared", package: "Shared"),
            ]
        ),
    ]
)
