import Foundation
import SwiftSDL
import SwiftSDLImage
#if canImport(System)
import System
#else
import SystemPackage
#endif

public class Resources {
    public private(set) var texIdle: UnsafeMutablePointer<SDL_Texture>

    public init(renderer: SDL_Renderer) throws {
        self.texIdle = loadTexture(renderer: renderer, file: "idle.png")
    }
}

func loadTexture(renderer: SDL_Renderer, file: String) -> UnsafeMutablePointer<SDL_Texture> {
    let io = SDL_IOFromFile(file, "rb")
    defer {
        _ = SDL_CloseIO(io)
    }

    guard let texture = IMG_LoadTexture_IO(renderer, io, false) else {
        fatalError()
    }

    return texture
}
