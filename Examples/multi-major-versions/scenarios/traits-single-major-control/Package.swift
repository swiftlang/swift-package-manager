// swift-tools-version: 6.1
import PackageDescription

// Control: ONE major only. Isolates the trait fixtures and plumbing from anything multi-major, so a failure in
// traits-both-majors/traits-one-major-only can be attributed to the second major.
//
// Expected: TraitsOneLegacy: SharedT major 1, traits ["Legacy"]
let package = Package(
    name: "traits-single-major-control",
    dependencies: [
        .package(path: "../libs/TraitsOneLegacy"),
    ],
    targets: [
        .executableTarget(
            name: "traitscontrol",
            dependencies: [
                .product(name: "TraitsOneLegacy", package: "TraitsOneLegacy"),
            ]
        ),
    ]
)
