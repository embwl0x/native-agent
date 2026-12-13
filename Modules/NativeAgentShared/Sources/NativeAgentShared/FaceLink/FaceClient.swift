import Foundation
// Blueprint: | `FaceClient.swift` | `FaceClient`, `FaceActHandler`: the one way a window view acts on the agent over the pipe |

@MainActor
public protocol FaceClient: AnyObject {
    var face: FaceFeed { get }
    func act(_ act: FaceAct) async throws -> FaceActReply
}

public protocol FaceActHandler: Sendable {
    func handle(_ act: FaceAct) async throws -> FaceActReply
}
