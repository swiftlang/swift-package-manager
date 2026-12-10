// swift-tools-version:999.0
import PackageDescription

let package = Package(
    name: "producer",
    products: [
        .library(
            name: "Paper",
            targets: ["Paper"],
        ),
        .library(
            name: "PaperLegacy",
            targets: ["PaperLegacy"],
            availability: .deprecated(
                reason: "PaperLegacy is superseded by Paper.",
                replacement: .renamed("Paper"),
            ),
        ),
        .library(
            name: "PaperExperimental",
            targets: ["PaperExperimental"],
            availability: .deprecated(
                reason: "PaperExperimental is going away with no replacement.",
            ),
        ),
        .executable(
            name: "paper-tool-old",
            targets: ["paper-tool-old"],
            availability: .deprecated(
                reason: "Migrate to the standalone paper-tools package.",
                replacement: .renamed("paper-tool", in: .registry(id: "paper-tools")),
            ),
        ),
    ],
    targets: [
        .target(name: "Paper"),
        .target(name: "PaperLegacy", dependencies: ["Paper"]),
        .target(name: "PaperExperimental"),
        .executableTarget(name: "paper-tool-old"),
    ]
)
