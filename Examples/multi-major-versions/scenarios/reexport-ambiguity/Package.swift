// swift-tools-version: 5.9
import PackageDescription

// Two libraries that each re-export a different major of Shared. One re-export is fine: the root gets Shared's
// symbols through it. With BOTH imported, `Token` exists in Shared_v1 and Shared_v2 and the root has no module
// name to qualify it with (neither is its own bucket), so the source has to qualify by the renamed module.
//
// Prediction: compiles by default; `-Xswiftc -DBOTH` fails with an ambiguity error on `Token`.
let package = Package(
    name: "reexport-ambiguity",
    dependencies: [
        .package(path: "../libs/ReOne"),
        .package(path: "../libs/ReTwo"),
    ],
    targets: [
        .executableTarget(
            name: "reexport",
            dependencies: [
                .product(name: "ReOne", package: "ReOne"),
                .product(name: "ReTwo", package: "ReTwo"),
            ]
        ),
    ]
)
