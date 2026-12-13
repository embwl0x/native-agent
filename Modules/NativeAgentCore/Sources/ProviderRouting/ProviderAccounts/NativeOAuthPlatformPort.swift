import AppKit
import Foundation
// Blueprint: | `NativeOAuthPlatformPort.swift` | `NativeOAuthPlatformPort`, `runAuthSession`, `isCanceledLogin`, `makeLoopbackSession`, `openBrowser`, `runLoopbackAuthSession` |

public protocol NativeOAuthPlatformPort: Sendable {
    @MainActor static func runAuthSession(authURL: URL, providerId: String) async throws -> URL
    static func isCanceledLogin(_ error: Error) -> Bool
}

public extension NativeOAuthPlatformPort {
    static func makeLoopbackSession(preferredPort: UInt16, path: String, displayName: String) throws -> NativeOAuthLoopbackCallbackServer {
        try NativeOAuthLoopbackCallbackServer(
            preferredPort: preferredPort, path: path, displayName: displayName
        )
    }

    @MainActor
    static func openBrowser(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    static func runLoopbackAuthSession(authURL: URL, port: UInt16, expectedState: String) async throws -> NativeOAuthFlow.LoopbackCallback {
        try await NativeOAuthLoopbackCallbackServer.runOpenAIAuthSession(
            authURL: authURL, port: port, expectedState: expectedState
        )
    }
}
