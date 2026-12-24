// swift-tools-version: 6.1
import PackageDescription

// SharedT 1.x declares {Logging (default), Legacy}; 2.x declares {Metrics (default), Tracing}. TraitsOneLegacy enables
// 'Legacy' on 1.x and TraitsTwoTracing enables 'Tracing' on 2.x. Each request is valid for the major it targets.
//
// Expected if traits are kept apart per major (stock semantics, each major in isolation):
//   TraitsOneLegacy: SharedT major 1, traits ["Legacy"]
//   TraitsTwoTracing: SharedT major 2, traits ["Tracing"]
// Prediction from reading Workspace+Traits (requests are recorded under the plain identity and unified across majors):
// each major is also handed the other's trait and rejects it as an undeclared trait, so this fails with an
// invalid-trait error instead of building.
let package = Package(
    name: "traits-both-majors",
    dependencies: [
        .package(path: "../libs/TraitsOneLegacy"),
        .package(path: "../libs/TraitsTwoTracing"),
    ],
    targets: [
        .executableTarget(
            name: "traitsboth",
            dependencies: [
                .product(name: "TraitsOneLegacy", package: "TraitsOneLegacy"),
                .product(name: "TraitsTwoTracing", package: "TraitsTwoTracing"),
            ]
        ),
    ]
)
