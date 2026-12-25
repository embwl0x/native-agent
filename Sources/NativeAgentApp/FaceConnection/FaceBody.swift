import Foundation
import NativeAgentShared
// Blueprint: | `FaceBody.swift` | `FaceBody`: what a window is joined to once the body stands: its feed, its acts, and what the body does as the window connects and goes |

struct FaceBody: Sendable {
    let source: FaceFeedSource
    let handler: any FaceActHandler
    let connected: @Sendable (UUID) async throws -> Void
    let disconnected: @Sendable (UUID?, String, Bool) async -> Void
}
