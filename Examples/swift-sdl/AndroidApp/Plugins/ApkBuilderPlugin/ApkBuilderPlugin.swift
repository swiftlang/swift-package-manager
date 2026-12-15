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
import PackagePlugin
import Foundation

@main
struct ApkBuilderPlugin: BuildToolPlugin {
    func createBuildCommands(
        context: PluginContext,
        target: Target,
        pluginSettings: [PluginSetting]
    ) async throws -> [Command] {
        let builder = try context.tool(named: "ApkBuilder")
        let buildSubDir = "$(CONFIGURATION)-$(TRIPLE)"
        let buildDir = context.pluginWorkDirectoryURL.appending(path: buildSubDir)

        let javaFiles: [URL] = (FileManager.default.subpaths(atPath: target.directoryURL.path)?.filter { $0.hasSuffix(".java") } ?? []).map {
            target.directoryURL.appending(path: $0)
        }
        let manifestFile = target.directoryURL.appending(path: "AndroidManifest.xml")

        var libs: [URL] = []
        var jars: [URL] = []
        recurseLinkDependencies(target: target) { dep in
            switch dep {
            case .product(let product):
                if let library = product as? LibraryProduct, library.kind == .dynamic {
                    libs.append(URL.buildProductsDir.appending(path: "lib\(library.name).so"))
                }
            case .target(let depTarget):
                for buildProduct in depTarget.buildProducts {
                    if let platforms = buildProduct.condition?.platforms, !platforms.contains(.android) {
                        continue
                    }
                    if buildProduct.url.pathExtension == "jar" {
                        jars.append(URL.buildProductsDir.appending(path: buildProduct.url.lastPathComponent))
                    }
                    if buildProduct.url.pathExtension == "so" {
                        libs.append(URL.buildProductsDir.appending(path: buildProduct.url.lastPathComponent))
                    }
                }
            default:
                break
            }
        }

        var environment = ["HOME": ProcessInfo.processInfo.environment["HOME"]!]
        if let developerDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] {
            environment["DEVELOPER_DIR"] = developerDir
        }
        // Needed to build for Android
        if let androidHome = ProcessInfo.processInfo.environment["ANDROID_HOME"] {
            environment["ANDROID_HOME"] = androidHome
        }
        if let androidNdkHome = ProcessInfo.processInfo.environment["ANDROID_NDK_HOME"] {
            environment["ANDROID_NDK_HOME"] = androidNdkHome
        }

        let apk = buildDir.appending(component: target.name + ".apk")

        return [
            .buildCommand(
                displayName: "Building \(target.name).apk",
                executable: builder.url,
                arguments: [
                    "--name", target.name,
                    "--manifest-file", manifestFile.path,
                    "--output-dir", buildDir.path,
                    "--swift-resource-dir", "$(SWIFT_RESOURCE_DIR)",
                    "--sysroot", "$(SYSROOT)",
                    "--products-dir", URL.buildProductsDir.path,
                ] + javaFiles.flatMap { ["--java-file", $0.path] } +
                    libs.flatMap { ["--lib", $0.path] } +
                    jars.flatMap { ["--jar", $0.path] },
                environment: environment,
                inputFiles: javaFiles + [manifestFile] + [
                ],
                outputFiles: [apk],
                alwaysOutOfDate: false,
                .when(platforms: [.android])
            ),
            .targetInfo(
                buildProducts: [
                    .buildProduct(apk)
                ]
            )
        ]
    }
}

func recurseLinkDependencies(target: Target, body: (TargetDependency) -> ()) {
    var visitedTargets: Set<String> = []
    var visitedProducts: Set<String> = []

    func visit(_ target: Target) {
        for dep in target.dependencies {
            // Skip if not link dependency or already visited
            switch dep {
            case .target(let target):
                if let sourceModule = target as? SourceModuleTarget, sourceModule.kind != .generic {
                    // Only follow regular source modules or non-source modules
                    continue
                }
                if !visitedTargets.insert(target.name).inserted {
                    continue
                }
            case .product(let product):
                guard product is LibraryProduct else {
                    continue
                }
                if !visitedProducts.insert(product.name).inserted {
                    continue
                }
            default:
                break
            }

            body(dep)

            // Recurse
            switch dep {
            case .target(let target):
                visit(target)
            case .product(let product):
                for target in product.targets {
                    visit(target)
                }
            default:
                break
            }
        }
    }

    visit(target)
}
