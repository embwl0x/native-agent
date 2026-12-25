import Foundation
import NativeAgentShared
// Blueprint: | `PaneSessions.swift` | `PaneSessions`: each live pane's one `FacePageSession` by its page (drafts, selection, folds and scroll), held by `AppModel` so the pane continues between its conversation, its HUD window and the Work pane's Pane tab; made only while the pane's slot holds it, so a host still drawing on its way out never makes it again; the host that mounted it last presents it (only that host hands the session the presentation it draws, so a leaving window still drawing never writes over the host that took the pane; a host presenting a face takes a pane no host presents), and its leaving clears the presentation; retired when the face feed removes the pane's slot, mounted or not: its presentation cleared first, so a waiting edit settlement wakes, then the session and its presenter dropped |

@MainActor
final class PaneSessions {
    private var held: [String: FacePageSession] = [:]
    private var presenters: [String: UUID] = [:]

    func session(_ page: String, live: Bool) -> FacePageSession? {
        if let session = held[page] { return session }
        guard live else { return nil }
        let session = FacePageSession()
        held[page] = session
        return session
    }

    func present(_ page: String, by host: UUID, _ shown: FacePageSession.Presented?, claiming: Bool = false) {
        if claiming || (presenters[page] == nil && shown != nil) { presenters[page] = host }
        guard presenters[page] == host else { return }
        held[page]?.presented = shown
    }

    func leave(_ page: String, by host: UUID) -> Bool {
        guard presenters[page] == host else { return false }
        presenters[page] = nil
        held[page]?.presented = nil
        return true
    }

    func end(_ page: String) {
        held[page]?.presented = nil
        held[page] = nil
        presenters[page] = nil
    }
}
