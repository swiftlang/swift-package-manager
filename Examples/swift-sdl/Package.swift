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
import CompilerPluginSupport
import Foundation

let package = Package(
    name: "swift-sdl",
    platforms: [
        .macOS(.v26), .iOS(.v26)
    ],
    products: [
        .executable(
            name: "MyAppExe",
            targets: ["MyAppExe"]
        ),
        .library(
            name: "MyAppSharedLib",
            type: .dynamic,
            targets: ["MyApp"]
        ),
        .plugin(
            name: "ApkBuilderPlugin",
            targets: ["ApkBuilderPlugin"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.6.1"),
        .package(url: "https://github.com/swiftlang/swift-subprocess", from: "0.5.0"),
        .package(url: "https://github.com/swiftlang/swift-syntax", from: "604.0.0"),
        .package(url: "https://github.com/apple/swift-system", from: "1.5.0"),
    ],
    targets: [

        // The SDL libraries built with the CMakeBuilder

        .custom(
            name: "SDL3",
            path: "SDL",
            linkerSettings: [
                .linkedLibrary("SDL3"),

                .linkedFramework("CoreMedia", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("CoreVideo", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("CoreAudio", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("AudioToolbox", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("AVFoundation", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("Foundation", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("GameController", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("Metal", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("QuartzCore", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("CoreHaptics", .when(platforms: [.macOS, .iOS])),
                .linkedLibrary("pthread", .when(platforms: [.macOS, .iOS])),

                .linkedLibrary("m", .when(platforms: [.macOS, .iOS, .android])),

                .linkedFramework("Cocoa", .when(platforms: [.macOS])),
                .linkedFramework("UniformTypeIdentifiers", .when(platforms: [.macOS])),
                .linkedFramework("IOKit", .when(platforms: [.macOS])),
                .linkedFramework("ForceFeedback", .when(platforms: [.macOS])),
                .linkedFramework("Carbon", .when(platforms: [.macOS])),
                .linkedFramework("UserNotifications", .when(platforms: [.macOS])),
                .linkedFramework("Security", .when(platforms: [.macOS])),

                .linkedFramework("CoreBluetooth", .when(platforms: [.iOS])),
                .linkedFramework("CoreGraphics", .when(platforms: [.iOS])),
                .linkedFramework("CoreMotion", .when(platforms: [.iOS])),
                .linkedFramework("OpenGLES", .when(platforms: [.iOS])),
                .linkedFramework("UIKit", .when(platforms: [.iOS])),

                .linkedLibrary("OpenSLES", .when(platforms: [.android])),
                .linkedLibrary("dl", .when(platforms: [.android])),
                .linkedLibrary("log", .when(platforms: [.android])),
                .linkedLibrary("android", .when(platforms: [.android])),
                .linkedLibrary("GLESv1_CM", .when(platforms: [.android])),
                .linkedLibrary("GLESv2", .when(platforms: [.android])),

                .linkedLibrary("kernel32", .when(platforms: [.windows])),
                .linkedLibrary("user32", .when(platforms: [.windows])),
                .linkedLibrary("gdi32", .when(platforms: [.windows])),
                .linkedLibrary("winmm", .when(platforms: [.windows])),
                .linkedLibrary("imm32", .when(platforms: [.windows])),
                .linkedLibrary("ole32", .when(platforms: [.windows])),
                .linkedLibrary("oleaut32", .when(platforms: [.windows])),
                .linkedLibrary("version", .when(platforms: [.windows])),
                .linkedLibrary("uuid", .when(platforms: [.windows])),
                .linkedLibrary("advapi32", .when(platforms: [.windows])),
                .linkedLibrary("setupapi", .when(platforms: [.windows])),
                .linkedLibrary("shell32", .when(platforms: [.windows])),
                .linkedLibrary("dinput8", .when(platforms: [.windows])),
            ],
            plugins: [
                .plugin(name: "CMakeBuilderPlugin", settings: [
                    // Arguments to the CMake configure
                    .setting(name: "cmakeArg", value: "-DSDL_TESTS=OFF"),
                    .setting(name: "cmakeArg", value: "-DSDL_TEST_LIBRARY=OFF"),
                    .setting(name: "cmakeArg", value: "-DSDL_EXAMPLES=OFF"),
                    // Command output files from the build dir
                    .setting(name: "output", value: "libSDL3.dylib", .when(platforms: [.macOS])),
                    .setting(name: "output", value: "libSDL3.so", .when(platforms: [.android])),
                    .setting(name: "output", values: ["SDL3.lib", "SDL3.dll"], .when(platforms: [.windows])),
                    .setting(name: "output", value: "SDL3-3.4.18.jar", .when(platforms: [.android])),
                    // Files in the install dir to be copied to build products
                    .setting(name: "product", value: "lib/libSDL3.0.dylib", .when(platforms: [.macOS])),
                    .setting(name: "product", value: "lib/libSDL3.dylib", .when(platforms: [.macOS])),
                    .setting(name: "product", value: "lib/libSDL3.so", .when(platforms: [.android])),
                    .setting(name: "product", value: "lib/SDL3.lib", .when(platforms: [.windows])),
                    .setting(name: "product", value: "lib/SDL3.dll", .when(platforms: [.windows])),
                    .setting(name: "product", value: "share/java/SDL3/SDL3-3.4.22.jar", .when(platforms: [.android])),
                    // The second value is the subdir for the product
                    .setting(name: "product", values: ["include/SDL3/SDL.h", "include/SDL3"]),
                    .setting(name: "product", values: ["include/SDL3/SDL_main.h", "include/SDL3"]),
                ]),
            ]
        ),
        .custom(
            name: "SDL3_image",
            dependencies: [
                "SDL3"
            ],
            path: "SDL_image",
            linkerSettings: [
                .linkedLibrary("SDL3_image"),
            ],
            plugins: [
                .plugin(name: "CMakeBuilderPlugin", settings: [
                    .setting(name: "cmakeArg", value: "-DSDLIMAGE_VENDORED=ON"),
                    .setting(name: "output", value: "libSDL3_image.so", .when(platforms: [.macOS, .android])),
                    .setting(name: "output", values: ["SDL3_image.lib", "SDL3_image.dll"], .when(platforms: [.windows])),
                    .setting(name: "product", value: "lib/libSDL3_image.dylib", .when(platforms: [.macOS])),
                    .setting(name: "product", value: "lib/libSDL3_image.0.dylib", .when(platforms: [.macOS])),
                    .setting(name: "product", value: "lib/libSDL3_image.0.4.10.dylib", .when(platforms: [.macOS])),
                    .setting(name: "product", value: "lib/libSDL3_image.so", .when(platforms: [.android])),
                    .setting(name: "product", values: ["include/SDL3_image/SDL_image.h", "include/SDL3_image"]),
                ])
            ]
        ),

        // Macros to help with SDL applications
        .macro(
            name: "SwiftSDLMacros",
            dependencies: [
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
            ]
        ),
        // Swift Binding for SDL
        .target(
            name: "SwiftSDL",
            dependencies: [
                "SwiftSDLMacros",
                "SDL3",
            ],
            plugins: [
                .plugin(name: "SwiftBindingGenPlugin", settings: [
                    .setting(name: "headerPrologue", value: "#define SDL_MAIN_USE_CALLBACKS 1"),
                    .setting(name: "headerInclude", values: ["SDL3/SDL.h", "SDL3/SDL_main.h"]),
                    .setting(name: "headerEpilogue", value: "#include <stddef.h>"),
                ])
            ]
        ),
        // Swift Binding for SDL_image
        .target(
            name: "SwiftSDLImage",
            dependencies: [
                "SwiftSDL",
                "SDL3_image",
            ],
            plugins: [
                .plugin(name: "SwiftBindingGenPlugin", settings: [
                    .setting(name: "headerInclude", values: ["SDL3_image/SDL_image.h"]),
                ])
            ]
        ),

        // the app which can then be packaged in multiple ways
        .target(
            name: "MyApp",
            dependencies: [
                "SwiftSDL",
                "SwiftSDLImage",
                .product(name: "SystemPackage", package: "swift-system"),
            ],
        ),

        // executable form of the app
        .executableTarget(
            name: "MyAppExe",
            dependencies: ["MyApp"],
        ),

        // The CMake Builder Plugin
        .plugin(
            name: "CMakeBuilderPlugin",
            capability: .buildTool,
            dependencies: ["CMakeToolchainGen"]
        ),
        .executableTarget(
            name: "CMakeToolchainGen",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
            ]
        ),

        // The Swift Binding Generator Plugin
        .plugin(
            name: "SwiftBindingGenPlugin",
            capability: .buildTool,
            dependencies: ["SwiftBindingGenerator"]
        ),
        .executableTarget(
            name: "SwiftBindingGenerator",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
            ]
        ),

        // APK Builder Plugin
        .plugin(
            name: "ApkBuilderPlugin",
            capability: .buildTool(),
            dependencies: ["ApkBuilder"]
        ),
        .executableTarget(
            name: "ApkBuilder",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
            ]
        ),
    ]
)
