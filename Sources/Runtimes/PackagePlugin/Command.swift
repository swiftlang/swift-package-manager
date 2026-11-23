//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Foundation

/// A command to run during the build.
///
/// A command includes the executable, command lines, environment variables, initial working directory, and so on.
/// All paths should be based on the ones that SwiftPM passes to the plugin in the target build context.
public enum Command {
    /// Returns a command that runs when any of its output files are needed by
    /// the build and are out-of-date.
    ///
    /// An output file is out-of-date if it doesn't exist, or if any input files
    /// have changed since the command was last run.
    ///
    /// - Note: the paths in the list of output files may depend on the list of
    ///   input file paths, but **must not** depend on reading the contents of
    ///   any input files. Use a `prebuildCommand`if the functionality of your plugin
    ///   requires you to read the contents of an input file.
    ///
    /// - parameters:
    ///   - displayName: An optional string to show in build logs and other
    ///     status areas.
    ///   - executable: The absolute path to the executable to invoke.
    ///   - arguments: The command-line arguments for the executable.
    ///   - environment: Any environment variable assignments visible to the
    ///     executable.
    ///   - inputFiles: A list of files on which the contents of output files may depend.
    ///     Any paths passed as `arguments` should typically be passed here as
    ///     well.
    ///   - outputFiles: A list of files to be generated or updated by the executable.
    ///     Any files recognizable by their extension as source files
    ///     (for example, `.swift`) are compiled into the target for which this command
    ///     was generated as if in its source directory; other files are treated
    ///     as resources as if explicitly listed in `Package.swift` using
    ///     `.process(...)`.
    @available(_PackageDescription, introduced: 6.0)
    case buildCommand(
        displayName: String?,
        executable: URL,
        arguments: [String],
        environment: [String: String] = [:],
        inputFiles: [URL] = [],
        outputFiles: [URL] = [],
        alwaysOutOfDate: Bool = false,
        condition: CommandCondition? = nil
    )

    /// Adds settings and build products to the target.
    @available(_PackageDescription, introduced: 999.0)
    case targetInfo(
        cSettings: [CSetting] = [],
        cxxSettings: [CXXSetting] = [],
        targetSettings: [TargetSetting] = [],
        buildProducts: [BuildProduct] = []
    )

    /// Returns a command that runs unconditionally before every build.
    ///
    /// Prebuild commands can have a significant performance impact
    /// and should only be used when there would be no way to know the
    /// list of output file paths without first reading the contents
    /// of one or more input files. Typically there is no way to
    /// determine this list without first running the command, so
    /// instead of encoding that list, the caller supplies an
    /// `outputFilesDirectory` parameter, and all files in that
    /// directory after the command runs are treated as the output files
    /// of the plugin.
    ///
    /// - parameters:
    ///   - displayName: An optional string to show in build logs and other
    ///     status areas.
    ///   - executable: The absolute path to the executable to invoke.
    ///   - arguments: The command-line arguments for the executable.
    ///   - environment: Any environment variable assignments visible to the executable.
    ///   - outputFilesDirectory: A directory into which the command writes its
    ///     output files.  The package manager compiles any files there recognizable by
    ///     their extension as source files (for example, `.swift`) into the target for which
    ///     this command was generated as if in its source directory; other
    ///     files are treated as resources as if explicitly listed in
    ///     `Package.swift` using `.process(...)`.
    @available(_PackageDescription, introduced: 6.0)
    case prebuildCommand(
        displayName: String?,
        executable: URL,
        arguments: [String],
        environment: [String: String] = [:],
        outputFilesDirectory: URL
    )
}

extension Command {
    public static func buildCommand(
        displayName: String?,
        executable: URL,
        arguments: [CustomStringConvertible],
        environment: [String: CustomStringConvertible] = [:],
        inputFiles: [URL] = [],
        outputFiles: [URL] = [],
        alwaysOutOfDate: Bool = false,
        _ condition: CommandCondition? = nil
    ) -> Command {
        self.buildCommand(
            displayName: displayName,
            executable: executable,
            arguments: arguments.map(\.description),
            environment: environment.mapValues { $0.description },
            inputFiles: inputFiles,
            outputFiles: outputFiles,
            alwaysOutOfDate: alwaysOutOfDate,
            condition: condition
        )
    }

    /// Returns a command that runs when any of its output files are needed by
    /// the build and are out-of-date.
    ///
    /// An output file is out-of-date if it doesn't exist, or if any input files
    /// have changed since the command was last run.
    ///
    /// - Note: the paths in the list of output files may depend on the list of
    ///   input file paths, but **must not** depend on reading the contents of
    ///   any input files. Such cases must be handled using a `prebuildCommand`.
    ///
    /// - parameters:
    ///   - displayName: An optional string to show in build logs and other
    ///     status areas.
    ///   - executable: The absolute path to the executable to invoke.
    ///   - arguments: Command-line arguments for the executable.
    ///   - environment: Environment variable assignments visible to the
    ///     executable.
    ///   - inputFiles: Files on which the contents of output files may depend.
    ///     Any paths passed as `arguments` should typically be passed here as
    ///     well.
    ///   - outputFiles: The files that the plugin generates or updates using the executable.
    ///     The package manager compiles any files recognizable by their extension as source files
    ///     (e.g. `.swift`) into the target for which this command
    ///     was generated as if in its source directory; other files are treated
    ///     as resources as if explicitly listed in `Package.swift` using
    ///     `.process(...)`.
    ///
    /// @DeprecationSummary {
    ///    Use ``buildCommand(displayName:executable:arguments:environment:inputFiles:outputFiles:)-swift.enum.case`` instead.
    /// }
    @available(_PackageDescription, deprecated: 6.0, message: "Use `URL` type instead of `Path`.")
    public static func buildCommand(
        displayName: String?,
        executable: Path,
        arguments: [CustomStringConvertible],
        environment: [String: CustomStringConvertible] = [:],
        inputFiles: [Path] = [],
        outputFiles: [Path] = []
    ) -> Command {
        self.buildCommand(
            displayName: displayName,
            executable: URL(fileURLWithPath: executable.stringValue),
            arguments: arguments.map(\.description),
            environment: environment.mapValues { $0.description },
            inputFiles: inputFiles.map { URL(fileURLWithPath: $0.stringValue) },
            outputFiles: outputFiles.map { URL(fileURLWithPath: $0.stringValue) }
        )
    }

    /// Returns a command that runs when any of its output files are needed
    /// by the build and are out-of-date.
    ///
    /// An output file is out-of-date if it doesn't exist, or if any input
    /// files have changed since the command was last run.
    ///
    /// - Note: the paths in the list of output files may depend on the list
    ///   of input file paths, but **must not** depend on reading the contents
    ///   of any input files. Use a `prebuildCommand`if the functionality of your plugin
    ///   requires you to read the contents of an input file.
    ///
    /// - parameters:
    ///   - displayName: An optional string to show in build logs and other
    ///     status areas.
    ///   - executable: The absolute path to the executable to invoke.
    ///   - arguments: The command-line arguments for the executable.
    ///   - environment: Any environment variable assignments visible to the executable.
    ///   - workingDirectory: Optional initial working directory when the executable
    ///     runs.
    ///   - inputFiles: A list of files on which the contents of output files may depend.
    ///     Any paths passed as `arguments` should typically be passed here as well.
    ///   - outputFiles: A list of files to be generated or updated by the executable.
    ///     Any files recognizable by their extension as source files
    ///     (for example, `.swift`) are compiled into the target for which this command
    ///     was generated as if in its source directory; other files are treated
    ///     as resources as if explicitly listed in `Package.swift` using
    ///     `.process(...)`.
    @available(*, unavailable, message: "specifying the initial working directory for a command is not supported")
    public static func buildCommand(
        displayName: String?,
        executable: Path,
        arguments: [CustomStringConvertible],
        environment: [String: CustomStringConvertible] = [:],
        workingDirectory: Path? = .none,
        inputFiles: [Path] = [],
        outputFiles: [Path] = []
    ) -> Command {
        self.buildCommand(
            displayName: displayName,
            executable: URL(fileURLWithPath: executable.stringValue),
            arguments: arguments.map(\.description),
            environment: environment.mapValues { $0.description },
            inputFiles: inputFiles.map { URL(fileURLWithPath: $0.stringValue) },
            outputFiles: outputFiles.map { URL(fileURLWithPath: $0.stringValue) }
        )
    }

    /// Returns a command that runs unconditionally before every build.
    ///
    /// Prebuild commands can have a significant performance impact
    /// and should only be used when there would be no way to know the
    /// list of output file paths without first reading the contents
    /// of one or more input files. Typically there is no way to
    /// determine this list without first running the command, so
    /// instead of encoding that list, the caller supplies an
    /// `outputFilesDirectory` parameter, and all files in that
    /// directory after the command runs are treated as output files.
    ///
    /// - parameters:
    ///   - displayName: An optional string to show in build logs and other
    ///     status areas.
    ///   - executable: The absolute path to the executable to invoke.
    ///   - arguments: The command-line arguments for the executable.
    ///   - environment: Any environment variable assignments visible to the executable.
    ///   - outputFilesDirectory: A directory into which the command writes its
    ///     output files.  Any files there recognizable by their extension as
    ///     source files (for example, `.swift`) are compiled into the target for which
    ///     this command was generated as if in its source directory; other
    ///     files are treated as resources as if explicitly listed in
    ///     `Package.swift` using `.process(...)`.
    /// @DeprecationSummary {
    ///   Use ``prebuildCommand(displayName:executable:arguments:environment:outputFilesDirectory:)-swift.enum.case`` instead.
    /// }
    @available(_PackageDescription, deprecated: 6.0, message: "Use `URL` type instead of `Path`.")
    public static func prebuildCommand(
        displayName: String?,
        executable: Path,
        arguments: [CustomStringConvertible],
        environment: [String: CustomStringConvertible] = [:],
        outputFilesDirectory: Path
    ) -> Command {
        self.prebuildCommand(
            displayName: displayName,
            executable: URL(fileURLWithPath: executable.stringValue),
            arguments: arguments.map(\.description),
            environment: environment.mapValues { $0.description },
            outputFilesDirectory: URL(fileURLWithPath: outputFilesDirectory.stringValue)
        )
    }

    /// Returns a command that runs unconditionally before every build.
    ///
    /// Because prebuild commands are run on every build, they can have a
    /// significant performance impact and should only be used when there
    /// would be no way to know the list of output file paths without first
    /// reading the contents of one or more input files. Typically there is
    /// no way to determine this list without first running the command, so
    /// instead of encoding that list, the caller supplies an
    /// `outputFilesDirectory` parameter, and all files in that directory
    /// after the command runs are treated as output files.
    ///
    /// - parameters:
    ///   - displayName: An optional string to show in build logs and other
    ///     status areas.
    ///   - executable: The absolute path to the executable to invoke.
    ///   - arguments: The command-line arguments for the executable.
    ///   - environment: Any environment variable assignments visible to the executable.
    ///   - workingDirectory: Optional initial working directory when the executable
    ///     runs.
    ///   - outputFilesDirectory: A directory into which the command writes its
    ///     output files.  Any files there recognizable by their extension as
    ///     source files (for example, `.swift`) are compiled into the target for which
    ///     this command was generated as if in its source directory; other
    ///     files are treated as resources as if explicitly listed in
    ///     `Package.swift` using `.process(...)`.
    @available(*, unavailable, message: "specifying the initial working directory for a command is not supported")
    public static func prebuildCommand(
        displayName: String?,
        executable: Path,
        arguments: [CustomStringConvertible],
        environment: [String: CustomStringConvertible] = [:],
        workingDirectory: Path? = .none,
        outputFilesDirectory: Path
    ) -> Command {
        self.prebuildCommand(
            displayName: displayName,
            executable: URL(fileURLWithPath: executable.stringValue),
            arguments: arguments.map(\.description),
            environment: environment.mapValues { $0.description },
            outputFilesDirectory: URL(fileURLWithPath: outputFilesDirectory.stringValue)
        )
    }
}

/// Extensions to make it easier to use the available build variables

public struct BuildVariable: CustomStringConvertible {
    public let description: String

    public static let configuration: BuildVariable = .init(description: "$(CONFIGURATION)")
    public static let triple: BuildVariable = .init(description: "$(TRIPLE)")
    public static let sdkroot: BuildVariable = .init(description: "$(SDKROOT)")
    public static let sysroot: BuildVariable = .init(description: "$(SYSROOT)")
    public static let clangResourceDir: BuildVariable = .init(description: "$(CLANG_RESOURCE_DIR)")
    public static let swiftResourceDir: BuildVariable = .init(description: "$(SWIFT_RESOURCE_DIR)")
    public static let buildProductsDir: BuildVariable = .init(description: "$(BUILD_PRODUCTS_DIR)")
}

extension String {
    /// The build configuration.
    public static let configuration: String = BuildVariable.configuration.description
    /// The compiler triple.
    public static let triple: String = BuildVariable.triple.description
}

extension URL {
    /// The root directory of the SDK.
    public static let sdkroot = URL(string: "file:///\(BuildVariable.sdkroot)")!
    /// The root directory of the system headers, libraries, utilities and data.
    public static let sysroot = URL(string: "file:///\(BuildVariable.sysroot)")!
    /// The directory containing the clang compiler runtime.
    public static let clangResourceDir = URL(string: "file:///\(BuildVariable.clangResourceDir)")!
    /// The directory containing the Swift standard library.
    public static let swiftResourceDir = URL(string: "file:///\(BuildVariable.swiftResourceDir)")!
    /// The directory where the build system places build products.
    public static let buildProductsDir = URL(string: "file:///\(BuildVariable.buildProductsDir)")!
}
