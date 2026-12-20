// swift-tools-version: 999.0
//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//
import PackageDescription

let package = Package(
    name: "AndroidApp",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: ".."),
    ],
    targets: [
        .custom(
            name: "AndroidApp",
            dependencies: [
                .product(name: "MyAppSharedLib", package: "swift-sdl"),
            ],
            plugins: [
                .plugin(name: "ApkBuilderPlugin", package: "swift-sdl", settings: [
                ])
            ],
        ),
    ]
)
