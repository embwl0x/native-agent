import Foundation
import NativeAgentShared
// Blueprint: | `HeldShell.swift` | `HeldShell`: the window around the conversation as it is kept between two runs: which conversation was open, how the window looks, the places and the conversation list, without what is unread, running or working |

struct HeldShell: Codable, Equatable, Sendable {
    private static let rowLimit = 80

    let active: String
    let settings: SettingsFace
    let layout: LayoutFace?
    let sessions: SessionListFace
    let rows: [String: SessionRowFace]

    @MainActor
    init?(_ model: AppModel) {
        let face = model.face
        guard let settings = face.slot(.settings).value(as: SettingsFace.self), settings.hasReadPreferences,
              face.slot(.sessionNavigation).value(as: SessionNavigationFace.self)?.hasLoadedIndex == true,
              var sessions = face.slot(.sessions).value(as: SessionListFace.self) else { return nil }
        var look = SettingsFace()
        look.preferences = settings.preferences
        look.persona.displayName = settings.persona.displayName
        look.hasReadPreferences = true
        var rows: [String: SessionRowFace] = [:]
        for session in [sessions.navigationIDs, sessions.rows, sessions.briefs].joined().prefix(Self.rowLimit) where rows[session] == nil {
            guard let row = face.slot(.session(session)).value(as: SessionRowFace.self), row.isPresent else { continue }
            rows[session] = SessionRowFace(title: row.title, preview: row.preview, surface: row.surface, date: row.date, isUnread: false,
                                           isPinned: row.isPinned, isRunning: false)
        }
        sessions.navigationIDs = sessions.navigationIDs.filter { rows[$0] != nil }
        sessions.rows = sessions.rows.filter { rows[$0] != nil }
        sessions.briefs = sessions.briefs.filter { rows[$0] != nil }
        sessions.working = []
        active = model.activeChatSessionId
        self.settings = look
        layout = face.slot(.layout).value(as: LayoutFace.self)
        self.sessions = sessions
        self.rows = rows
    }

    var values: [FaceKey: AnyFaceValue] {
        var values: [FaceKey: AnyFaceValue] = [
            .settings: AnyFaceValue(settings), .sessions: AnyFaceValue(sessions),
            .sessionNavigation: AnyFaceValue(SessionNavigationFace(hasLoadedIndex: true, issue: nil)),
        ]
        if let layout, layout.availability.value != nil { values[.layout] = AnyFaceValue(layout) }
        for (session, row) in rows { values[.session(session)] = AnyFaceValue(row) }
        return values
    }

    var nearest: [String] { Array([sessions.navigationIDs, sessions.rows].joined().prefix(6)) }
}
