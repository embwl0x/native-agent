import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `AppModel+ChatState.swift` | Drawing selections and explicit body refreshes, one of a scope under way and at most one after it, shared by all who asked meanwhile, so no answer is older than its asking; mounted views hold observations |

@MainActor
extension AppModel {
    func reloadPersonality() async { await refreshChatFace(.settings) }

    func refreshChatFace(_ scope: FaceRefreshScope) async {
        do {
            guard case .acknowledged = try await chatRefresh(scope).value else {
                throw chatProtocolFailure("a refresh acknowledgement.")
            }
        } catch {
            guard !Task.isCancelled else { return }
            setFailureStatus(error, action: "refresh the conversation")
        }
    }

    private func chatRefresh(_ scope: FaceRefreshScope) -> Task<FaceActReply, any Error> {
        if let queued = chatRefreshes[scope]?.queued { return queued }
        let preceding = chatRefreshes[scope]?.reading
        let task = Task {
            if let preceding { _ = await preceding.result }
            chatRefreshes[scope]?.queued = nil
            defer { if chatRefreshes[scope]?.queued == nil { chatRefreshes[scope] = nil } }
            return try await checkedFaceAct(.refresh(scope))
        }
        chatRefreshes[scope] = (reading: task, queued: task)
        return task
    }

}
