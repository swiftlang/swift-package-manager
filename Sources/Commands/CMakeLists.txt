# This source file is part of the Swift open source project
#
# Copyright (c) 2014 - 2022 Apple Inc. and the Swift project authors
# Licensed under Apache License v2.0 with Runtime Library Exception
#
# See http://swift.org/LICENSE.txt for license information
# See http://swift.org/CONTRIBUTORS.txt for Swift project authors

add_library(Commands
  Coverage/CoverageError.swift
  Coverage/CoverageFormatOutput.swift
  Coverage/CoverageOptions.swift
  Coverage/XcovArgument.swift
  PackageCommands/AddDependency.swift
  PackageCommands/AddProduct.swift
  PackageCommands/AddTarget.swift
  PackageCommands/AddTargetDependency.swift
  PackageCommands/AddSetting.swift
  PackageCommands/AddTargetPlugin.swift
  PackageCommands/APIDiff.swift
  PackageCommands/ArchiveSource.swift
  PackageCommands/AuditBinaryArtifact.swift
  PackageCommands/BuildServer.swift
  PackageCommands/CompletionCommand.swift
  PackageCommands/BuildCacheCommand.swift
  PackageCommands/ComputeChecksum.swift
  PackageCommands/Config.swift
  PackageCommands/Describe.swift
  PackageCommands/DumpCommands.swift
  PackageCommands/EditCommands.swift
  PackageCommands/Format.swift
  PackageCommands/GenerateSBOM.swift
  PackageCommands/Init.swift
  PackageCommands/Install.swift
  PackageCommands/Learn.swift
  PackageCommands/Migrate.swift
  PackageCommands/PluginCommand.swift
  PackageCommands/ResetCommands.swift
  PackageCommands/Resolve.swift
  PackageCommands/ShowDependencies.swift
  PackageCommands/ShowExecutables.swift
  PackageCommands/ShowTemplates.swift
  PackageCommands/ShowTraits.swift
  PackageCommands/SwiftPackageCommand.swift
  PackageCommands/ToolsVersionCommand.swift
  PackageCommands/Update.swift
  Snippets/CardEvent.swift
  Snippets/Cards/SnippetCard.swift
  Snippets/Cards/SnippetGroupCard.swift
  Snippets/Cards/TopCard.swift
  Snippets/CardStack.swift
  Snippets/Card.swift
  Snippets/Colorful.swift
  SwiftBuildCommand.swift
  SwiftRunCommand.swift
  SwiftTestCommand.swift
  CommandWorkspaceDelegate.swift
  FileContentsMerger.swift
  XUnitXMLMerger.swift
  TestCommands/TestTemplateCommand.swift
  Utilities/APIDigester.swift
  Utilities/DependenciesSerializer.swift
  Utilities/DescribedPackage.swift
  Utilities/DOTManifestSerializer.swift
  Utilities/MermaidPackageSerializer.swift
  Utilities/MultiRootSupport.swift
  Utilities/NonEmpty.swift
  Utilities/PlainTextEncoder.swift
  Utilities/PluginDelegate.swift
  Utilities/RefactoringSupport.swift
  Utilities/SymbolGraphExtract.swift
  Utilities/TestingSupport.swift
  Utilities/UTF8StreamDecoder.swift
  Utilities/XCTEvents.swift
  Utilities/_InternalInitSupport/PackageDependencyBuilder.swift
  Utilities/_InternalInitSupport/PackageInitializationDirectoryManager.swift
  Utilities/_InternalInitSupport/PackageInitializer.swift
  Utilities/_InternalInitSupport/RequirementResolver.swift
  Utilities/_InternalInitSupport/TemplateBuild.swift
  Utilities/_InternalInitSupport/TemplatePathResolver.swift
  Utilities/_InternalInitSupport/TemplatePluginCoordinator.swift
  Utilities/_InternalInitSupport/TemplatePluginManager.swift
  Utilities/_InternalInitSupport/TemplatePluginRunner.swift
  Utilities/_InternalTemplateTestSupport/TemplateTestDirectoryManager.swift
  Utilities/_InternalTemplateTestSupport/TemplateTester.swift
  Utilities/_InternalTemplateTestSupport/TemplateTesterManager.swift)
target_link_libraries(Commands PUBLIC
  SwiftCollections::OrderedCollections
  SwiftSyntax::SwiftRefactor
  SwiftSystem::SystemPackage
  ArgumentParser
  Basics
  BinarySymbols
  Build
  CoreCommands
  LLBuildManifest
  PackageGraph
  SBOMModel
  SourceControl
  SPMBuildCore
  SwiftBuildSupport
  SwiftFixIt
  SwiftPMBuildServer
  TSCBasic
  TSCUtility
  Workspace
  XCBuildSupport
  SwiftBuild::SwiftBuild
  SwiftToolsProtocols::BuildServerProtocol
  SwiftToolsProtocols::LanguageServerProtocol
  SwiftToolsProtocols::LanguageServerProtocolTransport
  SwiftSubprocess::Subprocess)
target_link_libraries(Commands PRIVATE
  DriverSupport
  $<$<NOT:$<PLATFORM_ID:Darwin>>:FoundationXML>)
# NOTE(compnerd) workaround for CMake not setting up include flags yet
set_target_properties(Commands PROPERTIES
  INTERFACE_INCLUDE_DIRECTORIES ${CMAKE_Swift_MODULE_DIRECTORY})

install(TARGETS Commands
  ARCHIVE DESTINATION lib
  LIBRARY DESTINATION lib
  RUNTIME DESTINATION bin)
