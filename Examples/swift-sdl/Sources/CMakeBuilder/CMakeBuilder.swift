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
import ArgumentParser
import Foundation
import Subprocess
#if canImport(System)
import System
#else
import SystemPackage
#endif

@main
struct CMakeBuilder: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Configures and builds the CMake project."
    )

    @Option(help: "The directory the CMake build is configured and run in.")
    var outputDir: FilePath

    @Option(help: "The sysroot directory")
    var sysroot: FilePath

    @Option(help: "The triple to build")
    var triple: Triple

    @Option(help: "The directory containing the project's CMakeLists.txt.")
    var sourceDir: FilePath

    @Option(help: "Arguments for the CMake configure step")
    var cmakeArg: [String] = []
    
    @Option(help: "Location of the Android NDK for the Android toolchain")
    var androidNdkHome: FilePath?

    @Option(help: "The targets to build.")
    var buildTarget: [String] = []

    @Option(help: "The directory to install to")
    var installDir: FilePath

    func run() async throws {
        if !FileManager.default.fileExists(atPath: outputDir.string) {
            try FileManager.default.createDirectory(atPath: outputDir.string, withIntermediateDirectories: true)
        }

        if !FileManager.default.fileExists(atPath: outputDir.appending("build.ninja").string) {
            try await configure()
        }

        try await build()
    }

    func configure() async throws {
        var arguments = [
            "-G", "Ninja",
            "-S", sourceDir.string,
            "-B", outputDir.string,
            "-Wno-author", // TODO: remember why this is here
        ] + cmakeArg.map { $0.starts(with: "\"") ? String($0.dropFirst().dropLast()) : $0 }

        print("arguments:", arguments.joined(separator: " "))

        if let toolchainFile = try generateToolchain() {
            arguments += [
                "--toolchain", toolchainFile.string,
            ]
        }

        let result = try await Subprocess.run(
            .name("cmake"),
            arguments: .init(arguments),
            output: .currentStandardOutput,
            error: .currentStandardError
        )
        guard result.terminationStatus.isSuccess else {
            throw CMakeError.configureError(result.terminationStatus)
        }
    }

        // Generate the toolchain for the build
    func generateToolchain() throws -> FilePath? {
        let contents: String

        if triple.vendor == "apple", triple.os.hasPrefix("macos") {
            // Building for host, don't need a toolchain file
            return nil
        } else if triple.os == "windows" {
            return nil
        } else if triple.os == "linux" {
            if let env = triple.env, env.starts(with: "android") {
                let androidNdkHome = ProcessInfo.processInfo.environment["ANDROID_NDK_HOME"]
                guard let androidNdkHome else {
                    throw CMakeError.androidNdkHomeNotSet
                }
                let ndkToolchain = androidNdkHome.appending("/build/cmake/android.toolchain.cmake")

                let version = env[env.index(env.startIndex, offsetBy: 7)...]

                let abi: String
                switch triple.arch {
                case "aarch64":
                    abi = "arm64-v8a"
                default:
                    fatalError("Unknown arch for Android")
                }

                contents = """
                set(ANDROID_ABI      "\(abi)"             CACHE STRING "Target ABI")
                set(ANDROID_PLATFORM "android-\(version)" CACHE STRING "Minimum API level")
                set(ANDROID_STL      "c++_static"         CACHE STRING "NDK C++ runtime")

                set(CMAKE_ANDROID_API_MIN \(version))

                include("\(ndkToolchain.replacing("\\", with: "/"))")
                """
            } else {
                contents = """
                set(CMAKE_SYSTEM_NAME Linux)
                set(CMAKE_SYSTEM_PROCESSOR \(triple.arch))

                set(CMAKE_C_COMPILER clang)
                set(CMAKE_C_COMPILER_TARGET \(triple))
                set(CMAKE_CXX_COMPILER clang++)
                set(CMAKE_CXX_COMPILER_TARGET \(triple))

                # Where to find the target's headers/libs
                #set(CMAKE_SYSROOT /path/to/sysroot)
                #set(CMAKE_FIND_ROOT_PATH /path/to/sysroot)

                # Search behavior for find_* commands
                #set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
                #set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
                #set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
                #set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
                """
            }
        } else {
            throw CMakeError.badTriple(triple)
        }

        let toolchainFile = outputDir.appending("cmake.toolchain")
        try contents.write(toFile: toolchainFile.string, atomically: true, encoding: .utf8)
        return toolchainFile
    }

    func build() async throws {
        let arguments = [
            "--build", outputDir.string,
        ] + buildTarget.flatMap { ["--target", $0]}

        _ = try await Subprocess.run(
            .name("cmake"),
            arguments: .init(arguments),
            // Needed to build for Android
            environment: .inherit.updating(["JDK_JAVAC_OPTIONS": "--release 17"]),
            output: .currentStandardOutput,
            error: .currentStandardError
        )
    }
}

extension FilePath: @retroactive ExpressibleByArgument {
    public init?(argument: String) {
        self.init(argument)
    }
}

struct Triple: ExpressibleByArgument, CustomStringConvertible {
    var arch: Substring
    var vendor: Substring
    var os: Substring
    var env: Substring?

    public init?(argument: String) {
        let components = argument.split(separator: "-")
        self.arch = components[0]
        self.vendor = components[1]
        self.os = components[2]
        self.env = components.count > 3 ? components[3] : nil
    }

    var description: String {
        let triple = "\(arch)-\(vendor)-\(os)"
        if let env {
            return triple + "-\(env)"
        } else {
            return triple
        }
    }
}

enum CMakeError: Error {
    case configureError(TerminationStatus)
    case badTriple(Triple)
    case androidNdkHomeNotSet
}
