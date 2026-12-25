import Foundation
import SwiftUI
import NativeAgentShared
import BodyRuntime
import DeskCore
// Blueprint: | `AppModel+ChatState.swift` | `AppModel`: Pinning, running conversations and pruning unseen chat state |

@MainActor
extension AppModel {
    func pruneStaleSessionChatState(knownSessionIds: Set<String>) async {
        let visible: Set<String>
        do {
            let face = try BodyFacePresentation.current(model: self)
            let scope = try await BodyQuietChatCommands(face: face).scope()
            visible = scope.detachedSessionIDs.union([scope.selectedSessionID])
        } catch {
            setFailureStatus(error, action: "read visible conversations before pruning chat state")
            return
        }
        guard Set(engine.transcripts.sessions.lazy.map(\.id)) == knownSessionIds else { return }
        let cached = engine.transcripts.loadedSessionIDs
        for sessionId in engine.turns.runtime.staleSessionIDs(
            cached: cached, known: knownSessionIds,
            keepVisible: { visible.contains($0) }
        ) {
            engine.transcripts.removeMessages(for: sessionId)
            engine.turns.runtime.pruneSessionState(sessionId)
        }
    }


    @MainActor
    func pinChatSessionForDetachedWindow(_ sessionId: String) async -> Bool {
        guard !sessionId.isEmpty else { return false }
        do {
            _ = try await engine.transcripts.pinSession(sessionId)
            return true
        } catch {
            statusText = "Pinned tab save is unconfirmed: \(error.localizedDescription)"
            return false
        }
    }


    var otherRunningChatSessionIDs: [String] {
        OtherRunningChats.otherRunning(
            streamingSessionIDs: face.slot(.turns).value(as: TurnSessionsFace.self)?.streamingSessionIDs ?? [],
            activeSessionID: activeChatSessionId,
            canonicalSessionIDs: face.slot(.sessions).select("allIDs", as: SessionListFace.self) { $0?.allIDs ?? [] }
        )
    }
}
