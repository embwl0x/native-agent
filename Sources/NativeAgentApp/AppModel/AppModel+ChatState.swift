import Foundation
import SwiftUI
import NativeAgentShared
import BodyRuntime
import DeskCore
// Blueprint: | `AppModel+ChatState.swift` | `AppModel`: Checked profile and transcript reads, pinning and pruning |

@MainActor
extension AppModel {
    func pruneSessionChatState(_ sessionId: String) async {
        engine.transcripts.removeMessages(for: sessionId)
        engine.turns.runtime.pruneSessionState(sessionId)
    }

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
        guard Set(engine.transcripts.sessions.map(\.id)) == knownSessionIds else { return }
        let cached = engine.transcripts.loadedSessionIDs
        for sessionId in engine.turns.runtime.staleSessionIDs(
            cached: cached, known: knownSessionIds,
            keepVisible: { visible.contains($0) }
        ) {
            guard !engine.transcripts.sessions.contains(where: { $0.id == sessionId }),
                  !visible.contains(sessionId) else { continue }
            await pruneSessionChatState(sessionId)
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
            streamingSessionIDs: turnSessionsFace?.streamingSessionIDs ?? [],
            activeSessionID: activeChatSessionId,
            canonicalSessionIDs: face.slot(.sessions).select("allIDs", as: SessionListFace.self) { $0?.allIDs ?? [] }
        )
    }
}

@MainActor
extension AppModel {


    func installDefaultsBackedSettingsObserver() {
        guard unsafe defaultsObserver == nil else { return }
        unsafe defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadDefaultsBackedSettings()
            }
        }
    }

    func reloadDefaultsBackedSettings() {
        guard !reloadingDefaults else { return }
        reloadingDefaults = true
        defer { reloadingDefaults = false }

        let defaults = UserDefaults.standard
        let selectedPersona = NativeChatTurnOptions.normalizedPickerPersona(PersonaSelection.current())
        if chatPersona != selectedPersona { chatPersona = selectedPersona }
        func string(_ key: String, _ fallback: String) -> String {
            defaults.string(forKey: key) ?? fallback
        }

        let fileAccess = string("chatFileAccess", "auto")
        if chatFileAccess != fileAccess { chatFileAccess = fileAccess }


    }
}

extension AppModel {

    var turnSessionsFace: TurnSessionsFace? {
        face.slot(.turns).value(as: TurnSessionsFace.self)
    }
}
