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

public protocol SwiftSDLApp {
    static var initFlags: SDL_InitFlags { get }

    init?()

    func handle(event: SDL_Event) -> SDL_AppResult
    func iterate() -> SDL_AppResult
}

/// Conforms the attached class to `SwiftSDLApp` and generates the main callbacks
@attached(extension, conformances: SwiftSDLApp)
@attached(peer, names: named(SDL_AppInit), named(SDL_AppEvent), named(SDL_AppIterate), named(SDL_AppQuit))
public macro SDLApp() = #externalMacro(module: "SwiftSDLMacros", type: "SDLAppMacro")

public extension SDL_Event {
    var eventType: SDL_EventType {
        #if os(Windows)
        SDL_EventType(Int32(self.type))
        #else
        SDL_EventType(self.type)
        #endif
    }
}

public func SDL_GetAudioStreamInputChannelMap(_ stream: SDL_AudioStream, _ count: inout CInt) -> [CInt] {
    if let entries = _SDL_GetAudioStreamInputChannelMap(stream.pointer, &count) {
        let buffer = UnsafeBufferPointer(start: entries, count: Int(count))
        return buffer.map { $0 }
    } else {
        return []
    }
}

public func SDL_GetAudioStreamOutputChannelMap(_ stream: SDL_AudioStream, _ count: inout CInt) -> [CInt] {
    if let entries = _SDL_GetAudioStreamOutputChannelMap(stream.pointer, &count) {
        let buffer = UnsafeBufferPointer(start: entries, count: Int(count))
        return buffer.map { $0 }
    } else {
        return []
    }
}

public func SDL_GetEnvironmentVariables(_ env: SDL_Environment) -> [String] {
    var p = _SDL_GetEnvironmentVariables(env.pointer)
    var entries: [String] = []
    while let entry = p?.pointee {
        entries.append(String(cString: entry))
        p = p?.advanced(by: 1)
    }
    return entries
}

public func SDL_GetGamepadBindings(_ gamepad: SDL_Gamepad, _ count: inout CInt) -> [UnsafeMutablePointer<SDL_GamepadBinding>?] {
    if let entries = _SDL_GetGamepadBindings(gamepad.pointer, &count) {
        let buffer = UnsafeBufferPointer(start: entries, count: Int(count))
        return buffer.map { $0 }
    } else {
        return []
    }
}

public func SDL_GetGamepadMapping(_ gamepad: SDL_Gamepad) -> String? {
    guard let mapping = _SDL_GetGamepadMapping(gamepad.pointer) else {
        return nil
    }

    return String(cString: mapping)
}

public func SDL_GlobStorageDirectory(_ storage: SDL_Storage, _ path: UnsafePointer<CChar>!, _ pattern: UnsafePointer<CChar>!, _ flags: SDL_GlobFlags, _ count: inout CInt) -> [String] {
    var p = _SDL_GlobStorageDirectory(storage.pointer, path, pattern, flags, &count)
    var entries: [String] = []
    while let entry = p?.pointee {
        entries.append(String(cString: entry))
        p = p?.advanced(by: 1)
    }
    return entries
}

public func SDL_GetTrayEntries(_ menu: SDL_TrayMenu, _ count: inout CInt) -> [SDL_TrayEntry] {
    if let entries = _SDL_GetTrayEntries(menu.pointer, &count) {
        let buffer = UnsafeBufferPointer(start: entries, count: Int(count))
        return buffer.map { .init($0) }
    } else {
        return []
    }
}

public func SDL_IOprintf(_ context: SDL_IOStream, _ fmt: UnsafePointer<CChar>!) -> size_t {
    fatalError("'_SDL_IOprintf' is unavailable: Variadic function is unavailable")
}

public func SDL_RenderDebugTextFormat(_ renderer: SDL_Renderer, _ x: CFloat, _ y: CFloat, _ fmt: UnsafePointer<CChar>!) -> CBool {
    fatalError("'_SDL_RenderDebugTextFormat' is unavailable: Variadic function is unavailable")
}
