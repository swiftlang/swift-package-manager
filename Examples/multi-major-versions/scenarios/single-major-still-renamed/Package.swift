// swift-tools-version: 5.9
import PackageDescription

// Only ONE major of Shared exists in this graph (LibOne, 1.x). Does the prototype still rename its modules?
//
// Prediction from the code: yes. `isMultipleMajorVersionPackage` is just "the identity is scoped" and the edge
// scoping scopes every versioned dependency, so every versioned package gets its modules renamed `<Name>_v<major>`
// even when there is nothing to disambiguate. Run it twice and compare the printed type name:
//   with --experimental-multiple-major-versions:  Shared_v1.Token
//   without the flag (stock behaviour):           Shared.Token
let package = Package(
    name: "single-major-rename",
    dependencies: [
        .package(path: "../libs/LibOne"),
    ],
    targets: [
        .executableTarget(name: "single", dependencies: [.product(name: "LibOne", package: "LibOne")]),
    ]
)
