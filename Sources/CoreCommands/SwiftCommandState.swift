//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import _Concurrency
public import ArgumentParser
public import Basics
package import Dispatch
public import class Foundation.ProcessInfo
public import struct Foundation.URL
public import struct Foundation.URLResourceValues
import PackageFingerprint
public import PackageGraph
import PackageLoading
@_spi(SwiftPMInternal)
public import PackageModel
import PackageRegistry
import PackageSigning
import SourceControl
public import SPMBuildCore
public import Workspace

#if USE_IMPL_ONLY_IMPORTS
@_implementationOnly
@_spi(SwiftPMInternal)
import DriverSupport
#else
@_spi(SwiftPMInternal)
import DriverSupport
#endif

#if canImport(WinSDK)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Bionic)
import Bionic
#endif

public import class Basics.AsyncProcess
public import func TSCBasic.exec
public import class TSCBasic.FileLock
public import enum TSCBasic.JSON
public import protocol TSCBasic.OutputByteStream
public import enum TSCBasic.ProcessEnv
public import struct TSCBasic.SHA256
public import enum TSCBasic.ProcessLockError
public import var TSCBasic.stderrStream
public import class TSCBasic.TerminalController
public import class TSCBasic.ThreadSafeOutputByteStream
public import enum TSCBasic.SystemError

import var TSCUtility.verbosity

typealias Diagnostic = Basics.Diagnostic

public struct ToolWorkspaceConfiguration {
    let shouldInstallSignalHandlers: Bool
    let wantsMultipleTestProducts: Bool
    let wantsREPLProduct: Bool

    public init(
        shouldInstallSignalHandlers: Bool = true,
        wantsMultipleTestProducts: Bool = false,
        wantsREPLProduct: Bool = false
    ) {
        self.shouldInstallSignalHandlers = shouldInstallSignalHandlers
        self.wantsMultipleTestProducts = wantsMultipleTestProducts
        self.wantsREPLProduct = wantsREPLProduct
    }
}

public typealias WorkspaceDelegateProvider = (
    _ observabilityScope: ObservabilityScope,
    _ outputHandler: @escaping (String, OutputCondition) -> Void,
    _ progressHandler: @escaping (Int64, Int64, String?) -> Void,
    _ inputHandler: @escaping (String, (String?) -> Void) -> Void
) -> WorkspaceDelegate

public typealias WorkspaceLoaderProvider = (_ fileSystem: FileSystem, _ observabilityScope: ObservabilityScope)
    -> WorkspaceLoader

public protocol _SwiftCommand {
    var globalOptions: GlobalOptions { get }
    var toolWorkspaceConfiguration: ToolWorkspaceConfiguration { get }
    var workspaceDelegateProvider: WorkspaceDelegateProvider { get }
    var workspaceLoaderProvider: WorkspaceLoaderProvider { get }

    // If a packagePath is specificed, this indicates that the command allows
    // creating the directory if it doesn't exist.
    var createPackagePath: Bool { get }
}

extension _SwiftCommand {
    public var toolWorkspaceConfiguration: ToolWorkspaceConfiguration {
        .init()
    }

    public var createPackagePath: Bool {
        return false
    }
}

public protocol SwiftCommand: ParsableCommand, _SwiftCommand {
    func run(_ swiftCommandState: SwiftCommandState) throws
}

extension SwiftCommand {
    public static var _errorLabel: String { "error" }

    public func run() throws {
        let swiftCommandState = try SwiftCommandState(
            options: globalOptions,
            toolWorkspaceConfiguration: self.toolWorkspaceConfiguration,
            workspaceDelegateProvider: self.workspaceDelegateProvider,
            workspaceLoaderProvider: self.workspaceLoaderProvider,
            createPackagePath: self.createPackagePath
        )
        defer {
            _ = createCacheDirFile(inDirectory: swiftCommandState.scratchDirectory)
            _ = createBuildSystemFile(
                inDirectory: swiftCommandState.scratchDirectory,
                for: swiftCommandState.options.build.configuration ?? swiftCommandState.preferredBuildConfiguration,
                buildSystem: swiftCommandState.options.build.buildSystem,
            )
        }

        // We use this to attempt to catch misuse of the locking APIs since we only release the lock from here.
        swiftCommandState.setNeedsLocking()

        var toolError: Error? = .none
        do {
            try self.run(swiftCommandState)
            if swiftCommandState.observabilityScope.errorsReported || swiftCommandState.executionStatus == .failure {
                throw ExitCode.failure
            }
        } catch {
            toolError = error
        }

        swiftCommandState.releaseLockIfNeeded()

        if globalOptions.build._buildSystem != .swiftbuild {
            swiftCommandState.observabilityScope.emit(
                .deprecatedBuildSystem(buildSystem: globalOptions.build._buildSystem)
            )
        }
        // wait for all observability items to process
        swiftCommandState.waitForObservabilityEvents(timeout: .now() + 5)

        if let toolError {
            throw toolError
        }
    }
}

package func createCacheDirFile(
    inDirectory directory: AbsolutePath,
    _ fileSystem: FileSystem = localFileSystem,
) -> AbsolutePath? {
    // https://bford.info/cachedir/
    let path = directory.appending("CACHEDIR.TAG")
    do {
        let contents = """
            Signature: 8a477f597d28d172789f06886806bc55
            # This file is a cache directory tag created by (Swift Package Manager).
            # For information about cache directory tags, see:
            #.   http://www.brynosaurus.com/cachedir/
            """
        try fileSystem.createDirectory(path.parentDirectory, recursive: true)
        _ = excludeFromBackups(directory: directory)
        try fileSystem.writeFileContents(path, string: contents)
        return path
    } catch {
        // Don't error out if we fail to create the CACHEDIR.TAG file, as this is not critical to the functioning of the tool.
        return nil
    }
}

/// Marks a directory as excluded from backups, for example for Time Machine.
package func excludeFromBackups(directory: AbsolutePath) -> Bool {
    #if os(macOS)
    do {
        var url = directory.asURL
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try url.setResourceValues(resourceValues)
        return true
    } catch {
        // Don't error out if we fail to create the file, as this is not critical to the functioning of the tool.
        return false
    }
    #else
    return false
    #endif
}

package func createBuildSystemFile(
    inDirectory directory: AbsolutePath,
    for configuration: BuildConfiguration,
    buildSystem: BuildSystemProvider.Kind,
    fileSystem fs: FileSystem = localFileSystem,
) -> AbsolutePath? {
    let path = directory.appending(".buildSystem_\(configuration)")
    do {
        try fs.createDirectory(path.parentDirectory, recursive: true)
        try fs.writeFileContents(path, string: "\(buildSystem)")
        return path
    } catch {
        // Don't error out if we fail to create the file, as this is not critical to the functioning of the tool.
        return nil
    }
}

public protocol AsyncSwiftCommand: AsyncParsableCommand, _SwiftCommand {
    func run(_ swiftCommandState: SwiftCommandState) async throws
    var inclueAdditionalScratchPathFiles: Bool { get }

}

extension AsyncSwiftCommand {
    public static var _errorLabel: String { "error" }

    public var inclueAdditionalScratchPathFiles: Bool { true }

    // FIXME: It doesn't seem great to have this be duplicated with `SwiftCommand`.
    public func run() async throws {
        let swiftCommandState = try SwiftCommandState(
            options: globalOptions,
            toolWorkspaceConfiguration: self.toolWorkspaceConfiguration,
            workspaceDelegateProvider: self.workspaceDelegateProvider,
            workspaceLoaderProvider: self.workspaceLoaderProvider,
            createPackagePath: self.createPackagePath
        )
        defer {
            if self.inclueAdditionalScratchPathFiles {
                _ = createCacheDirFile(inDirectory: swiftCommandState.scratchDirectory)
                _ = createBuildSystemFile(
                    inDirectory: swiftCommandState.scratchDirectory,
                    for: swiftCommandState.options.build.configuration ?? swiftCommandState.preferredBuildConfiguration,
                    buildSystem: swiftCommandState.options.build.buildSystem,
                )
            }
        }

        // We use this to attempt to catch misuse of the locking APIs since we only release the lock from here.
        swiftCommandState.setNeedsLocking()

        var toolError: Error? = .none
        do {
            try await self.run(swiftCommandState)
            if swiftCommandState.observabilityScope.errorsReported || swiftCommandState.executionStatus == .failure {
                throw ExitCode.failure
            }
        } catch {
            toolError = error
        }

        swiftCommandState.releaseLockIfNeeded()

        if globalOptions.build._buildSystem != .swiftbuild {
            swiftCommandState.observabilityScope.emit(
                .deprecatedBuildSystem(buildSystem: globalOptions.build._buildSystem)
            )
        }

        // wait for all observability items to process
        swiftCommandState.waitForObservabilityEvents(timeout: .now() + 5)

        if let toolError {
            throw toolError
        }
    }
}

public final class SwiftCommandState {
    #if os(Windows)
    // unfortunately this is needed for C callback handlers used by Windows shutdown handler
    static var cancellator: Cancellator?
    #endif

    /// The original working directory.
    public let originalWorkingDirectory: AbsolutePath

    /// The options of this tool.
    public let options: GlobalOptions

    /// Path to the root package directory, nil if manifest is not found.
    private var packageRoot: AbsolutePath?

    /// Helper function to get package root or throw error if it is not found.
    public func getPackageRoot() throws -> AbsolutePath {
        guard let packageRoot else {
            throw StringError("Could not find \(Manifest.filename) in this directory or any of its parent directories.")
        }
        return packageRoot
    }

    /// Get the current workspace root object.
    public func getWorkspaceRoot() throws -> PackageGraphRootInput {
        let packages: [AbsolutePath]

        if let workspace = options.locations.multirootPackageDataFile {
            packages = try self.workspaceLoaderProvider(self.fileSystem, self.observabilityScope)
                .load(workspace: workspace)
        } else {
            packages = try [self.getPackageRoot()]
        }

        return PackageGraphRootInput(packages: packages, traitConfiguration: self.traitConfiguration)
    }

    /// Scratch space (.build) directory.
    public var scratchDirectory: AbsolutePath

    /// Path to the shared security directory
    public let sharedSecurityDirectory: AbsolutePath

    /// Path to the shared cache directory
    public let sharedCacheDirectory: AbsolutePath

    /// Path to the shared configuration directory
    public let sharedConfigurationDirectory: AbsolutePath

    /// Path to the package manager's own resources directory.
    public let packageManagerResourcesDirectory: AbsolutePath?

    /// Path to the cross-compilation Swift SDKs directory.
    public let sharedSwiftSDKsDirectory: AbsolutePath

    /// Cancellator to handle cancellation of outstanding work when handling SIGINT
    public let cancellator: Cancellator

    /// The execution status of the tool.
    public var executionStatus: ExecutionStatus = .success

    /// Holds the currently active workspace.
    ///
    /// It is not initialized in init() because for some of the commands like `package init`, usage etc,
    /// a workspace is not needed. In fact it would be an error to ask for the workspace object
    /// for `package init` because the manifest file should *not* be present.
    private var _workspace: Workspace?
    private var _workspaceDelegate: WorkspaceDelegate?

    private let observabilityHandler: SwiftCommandObservabilityHandler

    /// The observability scope to emit diagnostics event on
    public let observabilityScope: ObservabilityScope

    /// The min severity at which to log diagnostics
    public let logLevel: Basics.Diagnostic.Severity

    // should use sandbox on external subcommands
    public var shouldDisableSandbox: Bool

    /// The file system in use
    public let fileSystem: FileSystem

    /// Provider which can create a `WorkspaceDelegate` if needed.
    private let workspaceDelegateProvider: WorkspaceDelegateProvider

    /// Provider which can create a `WorkspaceLoader` if needed.
    private let workspaceLoaderProvider: WorkspaceLoaderProvider

    private let toolWorkspaceConfiguration: ToolWorkspaceConfiguration

    private let environment: Environment

    private let hostTriple: Basics.Triple?

    private let targetInfo: JSON?

    package var preferredBuildConfiguration = BuildConfiguration.debug

    package let traitConfiguration: TraitConfiguration

    /// Create an instance of this tool.
    ///
    /// - parameter options: The command line options to be passed to this tool.
    public convenience init(
        options: GlobalOptions,
        toolWorkspaceConfiguration: ToolWorkspaceConfiguration = .init(),
        workspaceDelegateProvider: @escaping WorkspaceDelegateProvider,
        workspaceLoaderProvider: @escaping WorkspaceLoaderProvider,
        createPackagePath: Bool
    ) throws {
        // output from background activities goes to stderr, this includes diagnostics and output from build operations,
        // package resolution that take place as part of another action
        // CLI commands that have user facing output, use stdout directly to emit the final result
        // this means that the build output from "swift build" goes to stdout
        // but the build output from "swift test" goes to stderr, while the tests output go to stdout
        try self.init(
            outputStream: TSCBasic.stderrStream,
            options: options,
            toolWorkspaceConfiguration: toolWorkspaceConfiguration,
            workspaceDelegateProvider: workspaceDelegateProvider,
            workspaceLoaderProvider: workspaceLoaderProvider,
            createPackagePath: createPackagePath
        )
    }

    // marked internal for testing
    package init(
        outputStream: OutputByteStream,
        options: GlobalOptions,
        toolWorkspaceConfiguration: ToolWorkspaceConfiguration,
        workspaceDelegateProvider: @escaping WorkspaceDelegateProvider,
        workspaceLoaderProvider: @escaping WorkspaceLoaderProvider,
        createPackagePath: Bool,
        hostTriple: Basics.Triple? = nil,
        targetInfo: JSON? = nil,
        fileSystem: any FileSystem = localFileSystem,
        environment: Environment = .current
    ) throws {
        self.hostTriple = hostTriple
        self.targetInfo = targetInfo
        self.fileSystem = fileSystem
        self.environment = environment
        // first, bootstrap the observability system
        self.logLevel = options.logging.logLevel
        self.observabilityHandler = SwiftCommandObservabilityHandler(
            outputStream: outputStream,
            logLevel: self.logLevel,
            colorDiagnostics: options.logging.colorDiagnostics
        )
        let observabilitySystem = ObservabilitySystem(self.observabilityHandler)
        let observabilityScope = observabilitySystem.topScope
        self.observabilityScope = observabilityScope
        self.shouldDisableSandbox = options.security.shouldDisableSandbox
        self.toolWorkspaceConfiguration = toolWorkspaceConfiguration
        self.workspaceDelegateProvider = workspaceDelegateProvider
        self.workspaceLoaderProvider = workspaceLoaderProvider

        let cancellator = Cancellator(observabilityScope: self.observabilityScope)

        // In test contexts with @TaskLocal, use the task-local directory, otherwise capture the original working directory ASAP
        let cwd = TestContext.currentWorkingDirectory ?? self.fileSystem.currentWorkingDirectory

        guard let cwd else {
            self.observabilityScope.emit(error: "couldn't determine the current working directory")
            throw ExitCode.failure
        }
        self.originalWorkingDirectory = cwd

        do {
            try Self.postprocessArgParserResult(options: options, observabilityScope: self.observabilityScope)
            self.options = options

            // Turn the multiple-major-versions prototype on (or leave it off) before anything resolves or loads.
            MultiMajorVersions.isEnabled = options.resolver.enableMultipleMajorVersions

            // Honor package-path option is provided.
            try Self.chdirIfNeeded(
                packageDirectory: self.options.locations.packageDirectory,
                createPackagePath: createPackagePath
            )
        } catch {
            self.observabilityScope.emit(error)
            throw ExitCode.failure
        }

        if toolWorkspaceConfiguration.shouldInstallSignalHandlers {
            cancellator.installSignalHandlers()
        }
        self.cancellator = cancellator

        // Create local variables to use while finding build path to avoid capture self before init error.
        let packageRoot: AbsolutePath?
        if options.locations.skipResolvingPackagePaths {
            // Do not use the current working directory to determine the package root, as it will indirectly
            // cause us to reference its sources via their real instead of symlinked paths.
            guard let packageDirectory = options.locations.packageDirectory else {
                self.observabilityScope.emit(
                    error: "'--experimental-skip-resolving-package-paths' requires an explicit '--package-path'"
                )
                throw ExitCode.failure
            }
            packageRoot = packageDirectory
        } else {
            packageRoot = findPackageRoot(fileSystem: fileSystem)
        }

        self.packageRoot = packageRoot
        self.scratchDirectory =
            try BuildSystemUtilities.getEnvBuildPath(workingDir: cwd) ??
            options.locations.scratchDirectory ??
            (packageRoot ?? cwd).appending(".build")

        // make sure common directories are created
        self.sharedSecurityDirectory = try getSharedSecurityDirectory(options: options, fileSystem: fileSystem)
        self.sharedConfigurationDirectory = try getSharedConfigurationDirectory(
            options: options,
            fileSystem: fileSystem
        )
        self.sharedCacheDirectory = try getSharedCacheDirectory(options: options, fileSystem: fileSystem)
        if options.locations.deprecatedSwiftSDKsDirectory != nil {
            self.observabilityScope.emit(
                warning: "`--experimental-swift-sdks-path` is deprecated and will be removed in a future version of SwiftPM. Use `--swift-sdks-path` instead."
            )
        }

        if let packageManagerResourcesDirectory = options.locations.packageManagerResourcesDirectory {
            self.packageManagerResourcesDirectory = packageManagerResourcesDirectory
        } else if let cwd = localFileSystem.currentWorkingDirectory {
            self.packageManagerResourcesDirectory = try? AbsolutePath(validating: CommandLine.arguments[0], relativeTo: cwd)
                .parentDirectory.parentDirectory.appending(components: ["share", "pm"])
        } else {
            self.packageManagerResourcesDirectory = try? AbsolutePath(validating: CommandLine.arguments[0])
                .parentDirectory.parentDirectory.appending(components: ["share", "pm"])
        }

        self.sharedSwiftSDKsDirectory = try fileSystem.getSharedSwiftSDKsDirectory(
            explicitDirectory: options.locations.swiftSDKsDirectory ?? options.locations.deprecatedSwiftSDKsDirectory
        )

        // Set the trait configuration from user-passed trait options.
        self.traitConfiguration = .init(traitOptions: options.traits)

        // set global process logging handler
        AsyncProcess.loggingHandler = { self.observabilityScope.emit(debug: $0) }
    }

    static func postprocessArgParserResult(options: GlobalOptions, observabilityScope: ObservabilityScope) throws {
        if options.locations.multirootPackageDataFile != nil {
            observabilityScope.emit(.unsupportedFlag("--multiroot-data-file"))
        }

        if !options.build.architectures.isEmpty && options.build.customCompileTriple != nil {
            observabilityScope.emit(.mutuallyExclusiveArgumentsError(arguments: ["--arch", "--triple"]))
        }

        // --enable-test-discovery should never be called on darwin based platforms
        #if canImport(Darwin)
        if options.build.enableTestDiscovery {
            observabilityScope
                .emit(
                    warning: "'--enable-test-discovery' option is deprecated; tests are automatically discovered on all platforms"
                )
        }
        #endif

        if options.caching.shouldDisableManifestCaching {
            observabilityScope
                .emit(
                    warning: "'--disable-package-manifest-caching' option is deprecated; use '--manifest-caching' instead"
                )
        }

        if let _ = options.security.netrcFilePath, options.security.netrc == false {
            observabilityScope.emit(.mutuallyExclusiveArgumentsError(arguments: ["--disable-netrc", "--netrc-file"]))
        }

        if !options.build._deprecated_manifestFlags.isEmpty {
            observabilityScope.emit(warning: "'-Xmanifest' option is deprecated; use '-Xbuild-tools-swiftc' instead")
        }

        if options.build.enableTaskBacktraces {
            // Task backtraces require at least verbose output to be logged, unless
            // they're being captured in an event trace file.
            if !options.logging.verbose && !options.logging.veryVerbose && options.build.traceEventsFilePath == nil {
                observabilityScope.emit(
                    warning: "'--enable-task-backtraces' requires '--verbose', '--very-verbose', or '--trace-events-file'"
                )
            }

            // Task backtraces are only supported by the swiftbuild build system
            if options.build.buildSystem != .swiftbuild {
                observabilityScope.emit(
                    warning: "'--enable-task-backtraces' is only supported when using '--build-system swiftbuild'"
                )
            }
        }

        if options.build.traceEventsFilePath != nil {
            if options.build.buildSystem != .swiftbuild {
                observabilityScope.emit(
                    warning: "'--trace-events-file' is only supported when using '--build-system swiftbuild'"
                )
            }
        }
    }

    package func waitForObservabilityEvents(timeout: DispatchTime) {
        self.observabilityHandler.wait(timeout: timeout)
    }

    /// Returns the currently active workspace.
    public func getActiveWorkspace(emitDeprecatedConfigurationWarning: Bool = false, enableAllTraits: Bool = false) throws -> Workspace {
        if var workspace = _workspace {
            // if we decide to override the trait configuration, we can resolve accordingly for
            // calls like createSymbolGraphForPlugin.
            if enableAllTraits {
                workspace = workspace.updateConfiguration(with: .enableAllTraits)
            }
            return workspace
        }

        // Before creating the workspace, we need to acquire a lock on the build directory.
        try self.acquireLockIfNeeded()

        if self.options.resolver.skipDependencyUpdate {
            self.observabilityScope
                .emit(warning: "'--skip-update' option is deprecated and will be removed in a future release")
        }

        let delegate = self.workspaceDelegateProvider(
            self.observabilityScope,
            self.observabilityHandler.print,
            self.observabilityHandler.progress,
            self.observabilityHandler.prompt
        )

        let workspace = try self.makeWorkspace(
            location: .init(
                scratchDirectory: self.scratchDirectory,
                editsDirectory: self.getEditsDirectory(),
                resolvedVersionsFile: self.getResolvedVersionsFile(),
                localConfigurationDirectory: self.getLocalConfigurationDirectory(),
                sharedConfigurationDirectory: self.sharedConfigurationDirectory,
                sharedSecurityDirectory: self.sharedSecurityDirectory,
                sharedCacheDirectory: self.sharedCacheDirectory,
                emitDeprecatedConfigurationWarning: emitDeprecatedConfigurationWarning
            ),
            delegate: delegate
        )
        self._workspace = workspace
        self._workspaceDelegate = delegate
        return workspace
    }

    /// Creates a workspace for another root package, such as a checkout of a different revision.
    package func makeWorkspace(forRootPackage rootPath: AbsolutePath) throws -> Workspace {
        try self.makeWorkspace(
            location: .init(
                scratchDirectory: Workspace.DefaultLocations.scratchDirectory(forRootPackage: rootPath),
                editsDirectory: Workspace.DefaultLocations.editsDirectory(forRootPackage: rootPath),
                resolvedVersionsFile: Workspace.DefaultLocations.resolvedVersionsFile(forRootPackage: rootPath),
                localConfigurationDirectory: Workspace.DefaultLocations.configurationDirectory(forRootPackage: rootPath),
                sharedConfigurationDirectory: self.sharedConfigurationDirectory,
                sharedSecurityDirectory: self.sharedSecurityDirectory,
                sharedCacheDirectory: self.sharedCacheDirectory,
                emitDeprecatedConfigurationWarning: false
            ),
            delegate: nil
        )
    }

    private func makeWorkspace(location: Workspace.Location, delegate: WorkspaceDelegate?) throws -> Workspace {
        let targetTriple = try self.getTargetToolchain().targetTriple
        return try Workspace(
            fileSystem: self.fileSystem,
            location: location,
            authorizationProvider: self.getAuthorizationProvider(),
            registryAuthorizationProvider: self.getRegistryAuthorizationProvider(),
            configuration: .init(
                skipDependenciesUpdates: options.resolver.skipDependencyUpdate,
                prefetchBasedOnResolvedFile: options.resolver.shouldEnableResolverPrefetching,
                shouldCreateMultipleTestProducts: toolWorkspaceConfiguration.wantsMultipleTestProducts || options.build.buildSystem.shouldCreateMultipleTestProducts,
                createREPLProduct: toolWorkspaceConfiguration.wantsREPLProduct,
                additionalFileRules: options.build.buildSystem.additionalFileRules(targetTriple: targetTriple),
                sharedDependenciesCacheEnabled: self.options.caching.useDependenciesCache,
                fingerprintCheckingMode: self.options.security.fingerprintCheckingMode,
                signingEntityCheckingMode: self.options.security.signingEntityCheckingMode,
                skipSignatureValidation: !self.options.security.signatureValidation,
                sourceControlToRegistryDependencyTransformation: self.options.resolver
                    .sourceControlToRegistryDependencyTransformation?.workspaceConfiguration,
                defaultRegistry: self.options.resolver.defaultRegistryURL.flatMap {
                    // TODO: should supportsAvailability be a flag as well?
                    .init(url: $0, supportsAvailability: true)
                },
                manifestImportRestrictions: .none,
                usePrebuilts: self.options.caching.usePrebuilts,
                prebuiltsDownloadURL: options.caching.prebuiltsDownloadURL,
                prebuiltsRootCertPath: options.caching.prebuiltsRootCertPath,
                pruneDependencies: self.options.resolver.pruneDependencies,
                traitConfiguration: self.traitConfiguration
            ),
            cancellator: self.cancellator,
            initializationWarningHandler: { self.observabilityScope.emit(warning: $0) },
            customHostToolchain: self.getHostToolchain(),
            customManifestLoader: self.getManifestLoader(),
            delegate: delegate
        )
    }

    /// Purges all global caches without requiring workspace initialization.
    /// This method creates minimal cache managers directly and calls their purgeCache methods.
    public func purgeCaches(observabilityScope: ObservabilityScope) async throws {
        // Create repository manager for repository cache
        let repositoryManager = RepositoryManager(
            fileSystem: self.fileSystem,
            path: self.scratchDirectory.appending("repositories"),
            provider: GitRepositoryProvider(),
            cachePath: self.sharedCacheDirectory.appending("repositories"),
            initializationWarningHandler: { observabilityScope.emit(warning: $0) },
            delegate: nil
        )

        // Create manifest loader for manifest cache
        let manifestLoader = ManifestLoader(
            toolchain: try self.getHostToolchain(),
            cacheDir: Workspace.DefaultLocations.manifestsDirectory(at: self.sharedCacheDirectory),
            importRestrictions: nil,
            delegate: nil,
            pruneDependencies: false
        )

        // Create registry downloads manager for registry cache
        let registryClient = RegistryClient(
            configuration: .init(),
            fingerprintStorage: nil,
            fingerprintCheckingMode: .strict,
            skipSignatureValidation: false,
            signingEntityStorage: nil,
            signingEntityCheckingMode: .strict,
            authorizationProvider: nil,
            delegate: nil,
            checksumAlgorithm: SHA256()
        )

        let registryDownloadsManager = RegistryDownloadsManager(
            fileSystem: self.fileSystem,
            path: self.scratchDirectory.appending(components: "registry", "downloads"),
            cachePath: self.sharedCacheDirectory.appending(components: "registry", "downloads"),
            registryClient: registryClient,
            delegate: nil
        )

        // Purge all caches
        repositoryManager.purgeCache(observabilityScope: observabilityScope)
        registryDownloadsManager.purgeCache(observabilityScope: observabilityScope)
        await manifestLoader.purgeCache(observabilityScope: observabilityScope)
    }

    public func getRootPackageInformation(_ enableAllTraits: Bool = false) async throws -> (dependencies: [PackageIdentity: [PackageIdentity]], targets: [PackageIdentity: [String]]) {
        let workspace = try self.getActiveWorkspace(enableAllTraits: enableAllTraits)
        let root = try self.getWorkspaceRoot()
        let rootManifests = try await workspace.loadRootManifests(
            packages: root.packages,
            observabilityScope: self.observabilityScope
        )

        var identities = [PackageIdentity: [PackageIdentity]]()
        var targets = [PackageIdentity: [String]]()

        for rootManifest in rootManifests {
            let identity = PackageIdentity(path: rootManifest.key)
            identities[identity] = rootManifest.value.dependencies.map(\.identity)
            targets[identity] = rootManifest.value.targets.map { $0.name.spm_mangledToC99ExtendedIdentifier() }
        }

        return (identities, targets)
    }

    private static func chdirIfNeeded(packageDirectory: AbsolutePath?, createPackagePath: Bool) throws {
        if let packagePath = packageDirectory {
            do {
                try ProcessEnv.chdir(packagePath)
            } catch let SystemError.chdir(errorCode, path) {
                // If the command allows for the directory at the package path
                // to not be present then attempt to create it and chdir again.
                if createPackagePath {
                    try makeDirectories(packagePath)
                    try ProcessEnv.chdir(packagePath)
                } else {
                    throw SystemError.chdir(errorCode, path)
                }
            }
        }
    }

    private func getEditsDirectory() throws -> AbsolutePath {
        // TODO: replace multiroot-data-file with explicit overrides
        if let multiRootPackageDataFile = options.locations.multirootPackageDataFile {
            return multiRootPackageDataFile.appending("Packages")
        }
        return try Workspace.DefaultLocations.editsDirectory(forRootPackage: self.getPackageRoot())
    }

    private func getResolvedVersionsFile() throws -> AbsolutePath {
        // TODO: replace multiroot-data-file with explicit overrides
        if let multiRootPackageDataFile = options.locations.multirootPackageDataFile {
            return multiRootPackageDataFile.appending(
                components: "xcshareddata",
                "swiftpm",
                Workspace.DefaultLocations.resolvedFileName
            )
        }
        return try Workspace.DefaultLocations.resolvedVersionsFile(forRootPackage: self.getPackageRoot())
    }

    func getLocalConfigurationDirectory() throws -> AbsolutePath {
        // Otherwise, use the default path.
        // TODO: replace multiroot-data-file with explicit overrides
        if let multiRootPackageDataFile = options.locations.multirootPackageDataFile {
            // migrate from legacy location
            let legacyPath = multiRootPackageDataFile.appending(components: "xcshareddata", "swiftpm", "config")
            let newPath = Workspace.DefaultLocations
                .mirrorsConfigurationFile(
                    at: multiRootPackageDataFile
                        .appending(components: "xcshareddata", "swiftpm", "configuration")
                )
            return try Workspace.migrateMirrorsConfiguration(
                from: legacyPath,
                to: newPath,
                observabilityScope: self.observabilityScope
            )
        } else {
            // migrate from legacy location
            let legacyPath = try self.getPackageRoot().appending(components: ".swiftpm", "config")
            let newPath = try Workspace.DefaultLocations.mirrorsConfigurationFile(forRootPackage: self.getPackageRoot())
            return try Workspace.migrateMirrorsConfiguration(
                from: legacyPath,
                to: newPath,
                observabilityScope: self.observabilityScope
            )
        }
    }

    /// The default on-disk location for the build cache, used when caching
    /// is enabled but no explicit cache path is configured.
    public var defaultBuildCacheDirectory: AbsolutePath {
        self.sharedCacheDirectory.appending("build-cache")
    }

    /// Resolve the effective build cache configuration by merging, in
    /// decreasing order of precedence: command-line flags, the local (per
    /// package) configuration, and the shared (global) configuration.
    public func resolveBuildCacheConfiguration() throws -> BuildCacheConfiguration {
        try self._buildCacheConfiguration.get()
    }

    private lazy var _buildCacheConfiguration: Result<BuildCacheConfiguration, Swift.Error> = Result(catching: {
        let cliConfiguration = try self.options.buildCaching.resolved()

        let localBuildCacheFile = (try? self.getLocalConfigurationDirectory())
            .map { Workspace.DefaultLocations.buildCacheConfigurationFile(at: $0) }

        let configuration = try Workspace.Configuration.BuildCache(
            fileSystem: self.fileSystem,
            localBuildCacheFile: localBuildCacheFile,
            sharedBuildCacheFile: Workspace.DefaultLocations
                .buildCacheConfigurationFile(at: self.sharedConfigurationDirectory)
        )

        var resolved = cliConfiguration.merging(over: configuration.configuration)

        if resolved.enabled == true, resolved.casPath == nil {
            resolved.casPath = self.defaultBuildCacheDirectory
        }

        return resolved
    })

    public func getAuthorizationProvider() throws -> AuthorizationProvider? {
        var authorization = Workspace.Configuration.Authorization.default
        if !self.options.security.netrc {
            authorization.netrc = .disabled
        } else if let configuredPath = options.security.netrcFilePath {
            authorization.netrc = .custom(configuredPath)
        } else {
            authorization.netrc = .user
        }

        #if canImport(Security)
        authorization.keychain = self.options.security.keychain ? .enabled : .disabled
        #endif

        return try authorization.makeAuthorizationProvider(
            fileSystem: self.fileSystem,
            observabilityScope: self.observabilityScope
        )
    }

    public func getRegistryAuthorizationProvider(
        additionalRegistryURLs: [URL] = []
    ) throws -> AuthorizationProvider? {
        var authorization = Workspace.Configuration.Authorization.default
        if let configuredPath = options.security.netrcFilePath {
            authorization.netrc = .custom(configuredPath)
        } else {
            authorization.netrc = .user
        }

        // Don't use OS credential store if user wants netrc
        #if canImport(Security)
        authorization.keychain = self.options.security.forceNetrc ? .disabled : .enabled
        #endif

        return try authorization.makeRegistryAuthorizationProvider(
            fileSystem: self.fileSystem,
            observabilityScope: self.observabilityScope,
            registryURLs: { try self.configuredRegistryURLs() + additionalRegistryURLs }
        )
    }

    private func configuredRegistryURLs() throws -> [URL] {
        let registries = try Workspace.Configuration.Registries(
            fileSystem: self.fileSystem,
            localRegistriesFile: Workspace.DefaultLocations
                .registriesConfigurationFile(at: self.getLocalConfigurationDirectory()),
            sharedRegistriesFile: Workspace.DefaultLocations
                .registriesConfigurationFile(at: self.sharedConfigurationDirectory)
        ).configuration

        return registries.registryURLs + [self.options.resolver.defaultRegistryURL].compactMap { $0 }
    }

    /// Resolve the dependencies.
    public func resolve() async throws {
        let workspace = try getActiveWorkspace()
        let root = try getWorkspaceRoot()

        try await workspace.resolve(
            root: root,
            forceResolution: false,
            forceResolvedVersions: self.options.resolver.forceResolvedVersions,
            observabilityScope: self.observabilityScope
        )

        // Throw if there were errors when loading the graph.
        // The actual errors will be printed before exiting.
        guard !self.observabilityScope.errorsReported else {
            throw ExitCode.failure
        }
    }

    /// Fetch and load the complete package graph.
    ///
    /// - Parameters:
    ///   - explicitProduct: The product specified on the command line to a “swift run” or “swift build” command. This
    /// allows executables from dependencies to be run directly without having to hook them up to any particular target.
    @discardableResult
    public func loadPackageGraph(
        explicitProduct: String? = nil,
        testEntryPointPath: AbsolutePath? = nil
    ) async throws -> ModulesGraph {
        try await self.loadPackageGraph(
            explicitProduct: explicitProduct,
            enableAllTraits: false,
            testEntryPointPath: testEntryPointPath
        )
    }

    /// Fetch and load the complete package graph.
    ///
    /// - Parameters:
    ///   - explicitProduct: The product specified on the command line to a “swift run” or “swift build” command. This
    /// allows executables from dependencies to be run directly without having to hook them up to any particular target.
    ///   - exitOnError: Whether loading errors should cause this method to throw a failure exit code. Defaults to `true`.
    @discardableResult
    package func loadPackageGraph(
        explicitProduct: String? = nil,
        enableAllTraits: Bool = false,
        testEntryPointPath: AbsolutePath? = nil,
        exitOnError: Bool = true
    ) async throws -> ModulesGraph {
        do {
            let workspace = try getActiveWorkspace(enableAllTraits: enableAllTraits)

            // Create a dedicated observability scope for package graph loading so that the `packageGraphObservabilityScope.errorsReported`
            // below only considers errors reported from this call to `loadPackageGraph`. This ensures that in an interactive context like
            // when using `swift package experimental-build-server`, a package graph load which initially fails doesn't cause all subsequent
            // package graph load attempts to also fail due to sharing the same `errorsReported` bit.
            let packageGraphObservabilityScope = self.observabilityScope.makeChildScope(description: "Loading Package Graph")

            // Fetch and load the package graph.
            let graph = try await workspace.loadPackageGraph(
                rootInput: self.getWorkspaceRoot(),
                explicitProduct: explicitProduct,
                forceResolvedVersions: self.options.resolver.forceResolvedVersions,
                testEntryPointPath: testEntryPointPath,
                observabilityScope: packageGraphObservabilityScope
            )

            // Throw if there were errors when loading the graph.
            // The actual errors will be printed before exiting.
            guard !exitOnError || !packageGraphObservabilityScope.errorsReported else {
                throw ExitCode.failure
            }
            return graph
        } catch {
            throw error
        }
    }

    public func getPluginScriptRunner(customPluginsDir: AbsolutePath? = .none) throws -> PluginScriptRunner {
        let pluginsDir = try customPluginsDir ?? self.getActiveWorkspace().location.pluginWorkingDirectory
        let cacheDir = pluginsDir.appending("cache")
        let pluginScriptRunner = try DefaultPluginScriptRunner(
            fileSystem: self.fileSystem,
            cacheDir: cacheDir,
            toolchain: self.getHostToolchain(),
            extraPluginSwiftCFlags: self.options.build.pluginSwiftCFlags,
            enableSandbox: !self.shouldDisableSandbox,
            verboseOutput: self.logLevel <= .info
        )
        // register the plugin runner system with the cancellation handler
        self.cancellator.register(name: "plugin runner", handler: pluginScriptRunner)
        return pluginScriptRunner
    }

    /// Returns the user toolchain to compile the actual product.
    public func getTargetToolchain() throws -> UserToolchain {
        try self._targetToolchain.get()
    }

    public func getHostToolchain() throws -> UserToolchain {
        try self._hostToolchain.get()
    }

    /// Fetch the tools version for the root package in the currently active
    /// workspace.
    ///
    /// If there are multiple root packages, returns the lowest tools version.
    ///
    /// - Throws: If an error occurs when trying to resolve workspace details.
    /// - Returns: The current tools version, nil if no manifests are found.
    public func getToolsVersion() async throws -> ToolsVersion? {
        let workspace = try self.getActiveWorkspace()
        let root = try self.getWorkspaceRoot()
        let rootManifests = try await workspace.loadRootManifests(
            packages: root.packages,
            observabilityScope: self.observabilityScope
        )
        return rootManifests.values.map { $0.toolsVersion }.min()
    }

    func getManifestLoader() throws -> ManifestLoader {
        try self._manifestLoader.get()
    }

    public func canUseCachedBuildManifest(_ traitConfiguration: TraitConfiguration = .default, buildDescriptionPath: AbsolutePath) async throws -> Bool {
        if !self.options.caching.cacheBuildManifest {
            return false
        }

        let buildParameters = try self.productsBuildParameters
        let haveBuildManifestAndDescription =
            self.fileSystem.exists(buildParameters.llbuildManifest) &&
            self.fileSystem.exists(buildDescriptionPath)

        if !haveBuildManifestAndDescription {
            return false
        }

        // Perform steps for build manifest caching if we can enabled it.
        //
        // FIXME: We don't add edited packages in the package structure command yet (SR-11254).
        let hasEditedPackages = try await self.getActiveWorkspace().state.dependencies.contains(where: \.isEdited)
        if hasEditedPackages {
            return false
        }

        return true
    }

    // note: do not customize the OutputStream unless absolutely necessary
    // "customOutputStream" is designed to support build output redirection
    // but it is only expected to be used when invoking builds from "swift build" command.
    // in all other cases, the build output should go to the default which is stderr
    public func createBuildSystem(
        explicitBuildSystem: BuildSystemProvider.Kind? = .none,
        explicitProduct: String? = .none,
        enableAllTraits: Bool = false,
        cacheBuildManifest: Bool = true,
        shouldLinkStaticSwiftStdlib: Bool = false,
        productsBuildParameters: BuildParameters? = .none,
        toolsBuildParameters: BuildParameters? = .none,
        packageGraphLoader: (() async throws -> ModulesGraph)? = .none,
        outputStream: OutputByteStream? = .none,
        logLevel: Basics.Diagnostic.Severity? = nil,
        observabilityScope: ObservabilityScope? = .none,
        delegate: BuildSystemDelegate? = nil
    ) async throws -> BuildSystem {

        if self.options.build.useIntegratedSwiftDriver && self.options.build.buildSystem == .native {
            self.observabilityScope.emit(warning: "`--use-integrated-swift-driver` option is deprecated as the feature is not fully functional.")
        }

        let buildSystemProvider = self.defaultBuildSystemProvider
        var productsParameters = try productsBuildParameters ?? self.productsBuildParameters
        productsParameters.linkingParameters.shouldLinkStaticSwiftStdlib = shouldLinkStaticSwiftStdlib
        let buildSystem = try await buildSystemProvider.createBuildSystem(
            kind: explicitBuildSystem ?? self.options.build.buildSystem,
            explicitProduct: explicitProduct,
            enableAllTraits: enableAllTraits,
            cacheBuildManifest: cacheBuildManifest,
            productsBuildParameters: productsParameters,
            toolsBuildParameters: toolsBuildParameters,
            packageGraphLoader: packageGraphLoader,
            outputStream: outputStream,
            logLevel: logLevel ?? self.logLevel,
            observabilityScope: observabilityScope,
            delegate: delegate
        )

        // register the build system with the cancellation handler
        self.cancellator.register(name: "build system", handler: buildSystem.cancel)
        return buildSystem
    }

    static let entitlementsMacOSWarning = """
    `--enable-get-task-allow-entitlement` and `--disable-get-task-allow-entitlement` only have an effect \
    when building on macOS.
    """

    package func computeSDKRootOverride() -> AbsolutePath? {
        let sdkRootOverride = self.options.build.customCompileSDK
            ?? self.environment["SDKROOT"].flatMap { try? AbsolutePath(validating: $0) }
        guard let sdkRootOverride else {
            return nil
        }
        if let swiftSDKSelector = self.options.build.swiftSDKSelector {
            let source = self.options.build.customCompileSDK != nil
                ? "'--sdk'"
                : "the 'SDKROOT' environment variable"
            self.observabilityScope.emit(warning: "ignoring the SDK '\(sdkRootOverride)' specified using \(source) because the Swift SDK '\(swiftSDKSelector)' was selected with '--swift-sdk'")
            return nil
        } else {
            return sdkRootOverride
        }
    }

    private func _buildParams(
        toolchain: UserToolchain,
        destination: BuildParameters.Destination,
        prepareForIndexing: Bool
    ) throws -> BuildParameters {
        let triple = toolchain.targetTriple

        let dataPath = self.scratchDirectory.appending(
            component: triple.platformBuildPathComponent(buildSystem: self.options.build.buildSystem)
        )

        if self.options.build.getTaskAllowEntitlement != nil && !triple.isMacOSX {
            self.observabilityScope.emit(warning: Self.entitlementsMacOSWarning)
        }

        let prepareForIndexingMode: BuildParameters.PrepareForIndexingMode =
            switch (prepareForIndexing, self.options.build.prepareForIndexingNoLazy) {
            case (false, _): .off
            case (true, false): .on
            case (true, true): .noLazy
            }

        let buildCaching = try self.resolveBuildCacheConfiguration()
        // Build caching is only honored by the swiftbuild build system. Warn
        // once (for the target destination) if it is requested with another one.
        if destination == .target,
           self.options.build.buildSystem != .swiftbuild,
           !buildCaching.isEmpty
        {
            self.observabilityScope.emit(
                warning: "build caching is only supported by the 'swiftbuild' build system and will be ignored"
            )
        }

        return try BuildParameters(
            destination: destination,
            dataPath: dataPath,
            configuration: self.options.build.configuration ?? self.preferredBuildConfiguration,
            toolchain: toolchain,
            triple: triple,
            sdkRootOverride: self.computeSDKRootOverride(),
            flags: options.build.buildFlags,
            buildSystemKind: options.build.buildSystem,
            pkgConfigDirectories: options.locations.pkgConfigDirectories,
            customToolsetPaths: options.locations.toolsetPaths,
            architectures: options.build.architectures,
            workers: options.build.jobs,
            shouldCreateDylibForDynamicProducts: !self.options.build.shouldBuildDylibsAsFrameworks,
            sanitizers: options.build.enabledSanitizers,
            indexStoreMode: options.build.indexStoreMode.buildParameter,
            prepareForIndexing: prepareForIndexingMode,
            enableXCFrameworksOnLinux: options.build.enableXCFrameworksOnLinux,
            debuggingParameters: .init(
                debugInfoFormat: self.options.build.debugInfoFormat?.buildParameter,
                triple: triple,
                shouldEnableDebuggingEntitlement:
                self.options.build
                    .getTaskAllowEntitlement ??
                    (self.options.build.configuration ?? self.preferredBuildConfiguration == .debug),
                omitFramePointers: self.options.build.omitFramePointers
            ),
            driverParameters: .init(
                canRenameEntrypointFunctionName: DriverSupport.checkSupportedFrontendFlags(
                    flags: ["entry-point-function-name"],
                    toolchain: toolchain,
                    fileSystem: self.fileSystem
                ) && !options.build.sanitizers.contains(.fuzzer),
                enableParseableModuleInterfaces: self.options.build.shouldEnableParseableModuleInterfaces,
                explicitTargetDependencyImportCheckingMode: self.options.build.explicitTargetDependencyImportCheck
                    .modeParameter,
                useIntegratedSwiftDriver: self.options.build.useIntegratedSwiftDriver,
                isPackageAccessModifierSupported: DriverSupport.isPackageNameSupported(
                    toolchain: toolchain,
                    fileSystem: self.fileSystem
                )
            ),
            linkingParameters: .init(
                linkerDeadStrip: self.options.linker.linkerDeadStrip,
                linkTimeOptimizationMode: self.options.build.linkTimeOptimizationMode?.buildParameter,
                shouldDisableLocalRpath: self.options.linker.shouldDisableLocalRpath
            ),
            outputParameters: .init(
                isColorized: self.options.logging.colorDiagnostics,
                isVerbose: self.logLevel <= .info,
                enableTaskBacktraces: self.options.build.enableTaskBacktraces,
                traceEventsFilePath: try self.options.build.traceEventsFilePath.map {
                    try AbsolutePath(
                        validating: $0,
                        relativeTo: self.fileSystem.currentWorkingDirectory ?? .root
                    )
                }
            ),
            testingParameters: .init(
                enableTestability: destination == .target ? self.options.build.enableTestability : nil,
                forceTestDiscovery: self.options.build.enableTestDiscovery,
                // backwards compatibility, remove with --enable-test-discovery
                testEntryPointPath: self.options.build.testEntryPointPath
            ),
            stripProducts: self.options.build.stripProducts,
            shouldPreserveSymlinks: options.locations.skipResolvingPackagePaths,
            buildCaching: buildCaching,
        )
    }

    /// Return the build parameters for the host toolchain.
    public var toolsBuildParameters: BuildParameters {
        get throws {
            try self._toolsBuildParameters.get()
        }
    }

    private lazy var _toolsBuildParameters: Result<BuildParameters, Swift.Error> = Result(catching: {
        // Tools need to do a full build
        try self._buildParams(toolchain: self.getHostToolchain(), destination: .host, prepareForIndexing: false)
    })

    public var productsBuildParameters: BuildParameters {
        get throws {
            try self._productsBuildParameters.get()
        }
    }

    private lazy var _productsBuildParameters: Result<BuildParameters, Swift.Error> = Result(catching: {
        try self._buildParams(
            toolchain: self.getTargetToolchain(),
            destination: .target,
            prepareForIndexing: self.options.build.prepareForIndexing
        )
    })

    /// Lazily compute the target toolchain.
    private lazy var _targetToolchain: Result<UserToolchain, Swift.Error> = {
        let swiftSDK: SwiftSDK
        let hostSwiftSDK: SwiftSDK
        do {
            let hostToolchain = try _hostToolchain.get()
            hostSwiftSDK = hostToolchain.swiftSDK

            if self.options.build.deprecatedSwiftSDKSelector != nil {
                self.observabilityScope.emit(
                    warning: "`--experimental-swift-sdk` is deprecated and will be removed in a future version of SwiftPM. Use `--swift-sdk` instead."
                )
            }

            let store = SwiftSDKBundleStore(
                swiftSDKsDirectory: self.sharedSwiftSDKsDirectory,
                hostToolchainBinDir: hostToolchain.swiftCompilerPath.parentDirectory,
                fileSystem: self.fileSystem,
                observabilityScope: self.observabilityScope,
                outputHandler: { print($0.description) }
            )

            swiftSDK = try SwiftSDK.deriveTargetSwiftSDK(
                hostSwiftSDK: hostSwiftSDK,
                hostTriple: hostToolchain.targetTriple,
                customToolsets: self.options.locations.toolsetPaths,
                customCompileDestination: self.options.locations.customCompileDestination,
                customCompileTriple: self.options.build.customCompileTriple,
                customCompileToolchain: self.options.build.customCompileToolchain,
                customCompileSDK: self.options.build.customCompileSDK,
                swiftSDKSelector: self.options.build.swiftSDKSelector ?? self.options.build.deprecatedSwiftSDKSelector,
                architectures: self.options.build.architectures,
                store: store,
                observabilityScope: self.observabilityScope,
                fileSystem: self.fileSystem
            )
        } catch {
            return .failure(error)
        }
        // Check if we ended up with the host toolchain.
        if hostSwiftSDK == swiftSDK {
            return self._hostToolchain
        }

        return Result(catching: {
            try UserToolchain(
                swiftSDK: swiftSDK,
                environment: self.environment,
                customTargetInfo: targetInfo,
                observabilityScope: self.observabilityScope,
                fileSystem: self.fileSystem)
        })
    }()

    /// Lazily compute the host toolchain used to compile the package description.
    private lazy var _hostToolchain: Result<UserToolchain, Swift.Error> = Result(catching: {
        var hostSwiftSDK = try SwiftSDK.hostSwiftSDK(
            environment: self.environment,
            observabilityScope: self.observabilityScope
        )
        hostSwiftSDK.targetTriple = self.hostTriple

        return try UserToolchain(
            swiftSDK: hostSwiftSDK,
            environment: self.environment,
            customTargetInfo: targetInfo,
            observabilityScope: self.observabilityScope,
            fileSystem: self.fileSystem
        )
    })

    private lazy var _manifestLoader: Result<ManifestLoader, Swift.Error> = Result(catching: {
        let cachePath: AbsolutePath? = switch (
            self.options.caching.shouldDisableManifestCaching,
            self.options.caching.manifestCachingMode
        ) {
        case (true, _):
            // backwards compatibility
            .none
        case (false, .none):
            .none
        case (false, .local):
            self.scratchDirectory
        case (false, .shared):
            Workspace.DefaultLocations.manifestsDirectory(at: self.sharedCacheDirectory)
        }

        var extraManifestFlags = self.options.build.manifestFlags
        if self.logLevel <= .info {
            extraManifestFlags.append("-v")
        }

        return try ManifestLoader(
            // Always use the host toolchain's resources for parsing manifest.
            toolchain: self.getHostToolchain(),
            isManifestSandboxEnabled: !self.shouldDisableSandbox,
            cacheDir: cachePath,
            extraManifestFlags: extraManifestFlags,
            importRestrictions: .none,
            pruneDependencies: self.options.resolver.pruneDependencies
        )
    })

    /// An enum indicating the execution status of run commands.
    public enum ExecutionStatus {
        case success
        case failure
    }

    // MARK: - Locking

    // This is used to attempt to prevent accidental misuse of the locking APIs.
    private enum WorkspaceLockState {
        case unspecified
        case needsLocking
        case locked
        case unlocked
    }

    private var workspaceLockState: WorkspaceLockState = .unspecified
    private var workspaceLock: FileLock?

    fileprivate func setNeedsLocking() {
        assert(
            self.workspaceLockState == .unspecified,
            "attempting to `setNeedsLocking()` from unexpected state: \(self.workspaceLockState)"
        )
        self.workspaceLockState = .needsLocking
    }

    private func acquireLockIfNeeded() throws {
        guard !options.locations.skipAcquiringLock else {
            return
        }
        guard self.packageRoot != nil else {
            return
        }
        assert(
            self.workspaceLockState == .needsLocking,
            "attempting to `acquireLockIfNeeded()` from unexpected state: \(self.workspaceLockState)"
        )
        guard workspaceLock == nil else {
            throw InternalError("acquireLockIfNeeded() called multiple times")
        }
        self.workspaceLockState = .locked

        let workspaceLock = try FileLock.prepareLock(fileToLock: self.scratchDirectory)
        let lockFile = self.scratchDirectory.appending(".lock").pathString

        // Try a non-blocking lock first so that we can inform the user about an already running SwiftPM.
        do {
            try workspaceLock.lock(type: .exclusive, blocking: false)
            let pid = ProcessInfo.processInfo.processIdentifier
            try? String(pid).write(toFile: lockFile, atomically: true, encoding: .utf8)
        } catch ProcessLockError.unableToAquireLock(let errno) {
            if errno == EWOULDBLOCK {
                let lockingPID = try? String(contentsOfFile: lockFile, encoding: .utf8)
                let pidInfo = lockingPID.map { "(PID: \($0)) " } ?? ""

                if self.options.locations.ignoreLock {
                    self.outputStream
                        .write(
                            "Another instance of SwiftPM \(pidInfo)is already running using '\(self.scratchDirectory)', but this will be ignored since `--ignore-lock` has been passed"
                                .utf8
                        )
                    self.outputStream.flush()
                } else {
                    self.outputStream
                        .write(
                            "Another instance of SwiftPM \(pidInfo)is already running using '\(self.scratchDirectory)', waiting until that process has finished execution..."
                                .utf8
                        )
                    self.outputStream.flush()

                    // Only if we fail because there's an existing lock we need to acquire again as blocking.
                    try workspaceLock.lock(type: .exclusive, blocking: true)

                    let pid = ProcessInfo.processInfo.processIdentifier
                    try? String(pid).write(toFile: lockFile, atomically: true, encoding: .utf8)
                }
            }
        }

        self.workspaceLock = workspaceLock
    }

    fileprivate func releaseLockIfNeeded() {
        // Never having acquired the lock is not an error case.
        assert(
            self.workspaceLockState == .locked || self.workspaceLockState == .needsLocking,
            "attempting to `releaseLockIfNeeded()` from unexpected state: \(self.workspaceLockState)"
        )
        self.workspaceLockState = .unlocked

        self.workspaceLock?.unlock()
    }
}

extension BuildSystemProvider.Kind {
    fileprivate var shouldCreateMultipleTestProducts: Bool {
        switch self {
        case .xcode, .swiftbuild:
            return true
        case .native:
            return false
        }
    }

    fileprivate func additionalFileRules(targetTriple: Triple) -> [FileRuleDescription] {
        switch self {
        case .xcode:
            FileRuleDescription.xcbuildFileTypes
        case .swiftbuild:
            FileRuleDescription.swiftBuildFileTypes(targetTriple: targetTriple)
        case .native:
            FileRuleDescription.swiftpmFileTypes
        }
    }
}

/// Returns path of the nearest directory containing the manifest file w.r.t
/// current working directory.
private func findPackageRoot(fileSystem: FileSystem) -> AbsolutePath? {
    guard var root = fileSystem.currentWorkingDirectory else {
        return nil
    }
    // FIXME: It would be nice to move this to a generalized method which takes path and predicate and
    // finds the lowest path for which the predicate is true.
    while !fileSystem.isFile(root.appending(component: Manifest.filename)) {
        root = root.parentDirectory
        guard !root.isRoot else {
            return nil
        }
    }
    return root
}

private func getSharedSecurityDirectory(options: GlobalOptions, fileSystem: FileSystem) throws -> AbsolutePath {
    if let explicitSecurityDirectory = options.locations.securityDirectory {
        // Create the explicit security path if necessary
        if !fileSystem.exists(explicitSecurityDirectory) {
            try fileSystem.createDirectory(explicitSecurityDirectory, recursive: true)
        }
        return explicitSecurityDirectory
    } else {
        // further validation is done in workspace
        return try fileSystem.swiftPMSecurityDirectory
    }
}

private func getSharedConfigurationDirectory(options: GlobalOptions, fileSystem: FileSystem) throws -> AbsolutePath {
    if let explicitConfigurationDirectory = options.locations.configurationDirectory {
        // Create the explicit config path if necessary
        if !fileSystem.exists(explicitConfigurationDirectory) {
            try fileSystem.createDirectory(explicitConfigurationDirectory, recursive: true)
        }
        return explicitConfigurationDirectory
    } else {
        // further validation is done in workspace
        return try fileSystem.swiftPMConfigurationDirectory
    }
}

private func getSharedCacheDirectory(options: GlobalOptions, fileSystem: FileSystem) throws -> AbsolutePath {
    if let explicitCacheDirectory = options.locations.cacheDirectory {
        // Create the explicit cache path if necessary
        if !fileSystem.exists(explicitCacheDirectory) {
            try fileSystem.createDirectory(explicitCacheDirectory, recursive: true)
        }
        return explicitCacheDirectory
    } else {
        // further validation is done in workspace
        return try fileSystem.swiftPMCacheDirectory
    }
}

extension Basics.Diagnostic {
    static func unsupportedFlag(_ flag: String) -> Self {
        .warning("\(flag) is an *unsupported* option which can be removed at any time; do not rely on it")
    }
}

// MARK: - Support for loading external workspaces

public protocol WorkspaceLoader {
    func load(workspace: AbsolutePath) throws -> [AbsolutePath]
}

// MARK: - Diagnostics

extension SwiftCommandState {
    // FIXME: deprecate these one we are further along refactoring the call sites that use it
    /// The stream to print standard output on.
    public var outputStream: OutputByteStream {
        self.observabilityHandler.outputStream
    }
}

extension Workspace.ManagedDependency {
    fileprivate var isEdited: Bool {
        if case .edited = self.state { return true }
        return false
    }
}

extension LoggingOptions {
    fileprivate var logLevel: Diagnostic.Severity {
        if self.verbose {
            .info
        } else if self.veryVerbose {
            .debug
        } else if self.quiet {
            .error
        } else {
            .warning
        }
    }
}

extension ResolverOptions.SourceControlToRegistryDependencyTransformation {
    fileprivate var workspaceConfiguration: WorkspaceConfiguration.SourceControlToRegistryDependencyTransformation {
        switch self {
        case .disabled:
            .disabled
        case .identity:
            .identity
        case .swizzle:
            .swizzle
        }
    }
}

extension BuildOptions.StoreMode {
    fileprivate var buildParameter: BuildParameters.IndexStoreMode {
        switch self {
        case .autoIndexStore:
            .auto
        case .enableIndexStore:
            .on
        case .disableIndexStore:
            .off
        }
    }
}

extension BuildOptions.TargetDependencyImportCheckingMode {
    fileprivate var modeParameter: BuildParameters.TargetDependencyImportCheckingMode {
        switch self {
        case .none:
            .none
        case .warn:
            .warn
        case .error:
            .error
        }
    }
}

extension BuildOptions.LinkTimeOptimizationMode {
    fileprivate var buildParameter: BuildParameters.LinkTimeOptimizationMode? {
        switch self {
        case .full:
            .full
        case .thin:
            .thin
        }
    }
}

extension BuildOptions.DebugInfoFormat {
    fileprivate var buildParameter: BuildParameters.DebugInfoFormat {
        switch self {
        case .dwarf:
            .dwarf
        case .codeview:
            .codeview
        case .none:
            .none
        }
    }
}

extension SwiftCommandState {

    /// Test helper utility for managing task-local currentWorkingDirectory in parallel tests.
    /// This allows tests to use @TaskLocal to virtualize the current working directory without polluting the process-level working directory that would afffect other parallel tests.
    @_spi(SwiftPMCoreCommandsTestSupport)
    public enum TestContext {
        @TaskLocal
        public static var currentWorkingDirectory: AbsolutePath?
    }
    /// Temporarily switch to a different package directory and execute the provided closure you provide.
    ///
    /// This method temporarily changes the current working directory and workspace context
    /// to operate on a different package. It handles all the necessary state management
    /// including workspace initialization, file system changes, and cleanup.
    ///
    /// - Parameters:
    ///   - packagePath: The absolute path to switch to.
    ///   - createPackagePath: A Boolean value that indicates whether to create the directory if it doesn't exist.
    ///   - perform: The closure to execute in the temporary workspace context.
    /// - Returns: The result of the performed closure.
    /// - Throws: Any error thrown by the closure or during workspace setup.
    public func withTemporaryWorkspace<R>(
        switchingTo packagePath: AbsolutePath,
        createPackagePath: Bool = true,
        perform: @escaping (Workspace, PackageGraphRootInput) async throws -> R
    ) async throws -> R {
        let originalWorkspace = self._workspace
        let originalDelegate = self._workspaceDelegate
        let originalWorkingDirectory = self.fileSystem.currentWorkingDirectory
        let originalLock = self.workspaceLock
        let originalLockState = self.workspaceLockState

        let isTestContext = TestContext.currentWorkingDirectory != nil

        if !isTestContext {
            try Self.chdirIfNeeded(packageDirectory: packagePath, createPackagePath: createPackagePath)
        }

        // Reset for new context
        self._workspace = nil
        self._workspaceDelegate = nil
        self.workspaceLock = nil
        self.workspaceLockState = .needsLocking

        defer {
            if self.workspaceLockState == .locked {
                self.releaseLockIfNeeded()
            }

            // Restore lock state
            self.workspaceLock = originalLock
            self.workspaceLockState = originalLockState

            if !isTestContext, let cwd = originalWorkingDirectory {
                try? Self.chdirIfNeeded(packageDirectory: cwd, createPackagePath: false)
                do {
                    self.scratchDirectory = try BuildSystemUtilities.getEnvBuildPath(workingDir: cwd)
                        ?? (packageRoot ?? cwd).appending(component: ".build")
                } catch {
                    self.scratchDirectory = (packageRoot ?? cwd).appending(component: ".build")
                }
            }

            self._workspace = originalWorkspace
            self._workspaceDelegate = originalDelegate
        }

        // Set up new context
        self.packageRoot = findPackageRoot(fileSystem: self.fileSystem)

        // If testing, use task-local directory, otherwise use actual filesystem cwd
        let effectiveCwd = TestContext.currentWorkingDirectory ?? self.fileSystem.currentWorkingDirectory

        if let cwd = effectiveCwd {
            self.scratchDirectory = try BuildSystemUtilities
                .getEnvBuildPath(workingDir: cwd) ?? (self.packageRoot ?? cwd).appending(".build")
        }

        let tempWorkspace = try self.getActiveWorkspace()
        let tempRoot = try self.getWorkspaceRoot()

        return try await perform(tempWorkspace, tempRoot)
    }
}

extension Basics.Diagnostic {
    public static func mutuallyExclusiveArgumentsError(arguments: [String]) -> Self {
        .error(arguments.map { "'\($0)'" }.spm_localizedJoin(type: .conjunction) + " are mutually exclusive")
    }

    package static func deprecatedBuildSystem(buildSystem: BuildSystemProvider.Kind) -> Self {
        .warning(
            "'--build-system \(buildSystem)' has been deprecated and will be removed in a future release; please report an issue at https://github.com/swiftlang/swift-package-manager/issues if you are unable to adopt the default build system."
        )
    }
}