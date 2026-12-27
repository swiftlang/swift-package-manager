// swift-tools-version: 6.1
import PackageDescription

// Only 1.x is asked for a non-default trait ('Legacy'); the 2.x consumer asks for nothing, i.e. its defaults.
//
// Expected if traits are kept apart per major:
//   TraitsOneLegacy: SharedT major 1, traits ["Legacy"]
//   TraitsTwoDefault: SharedT major 2, traits ["Metrics"]
// Prediction: the 'Legacy' request leaks onto 2.x (which does not declare it), so 2.x is either rejected with an
// invalid-trait error or built with a trait set that is not its defaults.
let package = Package(
    name: "traits-one-major-only",
    dependencies: [
        .package(path: "../libs/TraitsOneLegacy"),
        .package(path: "../libs/TraitsTwoDefault"),
    ],
    targets: [
        .executableTarget(
            name: "traitsone",
            dependencies: [
                .product(name: "TraitsOneLegacy", package: "TraitsOneLegacy"),
                .product(name: "TraitsTwoDefault", package: "TraitsTwoDefault"),
            ]
        ),
    ]
)
