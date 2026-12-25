import SwiftUI
import NativeAgentShared
// Blueprint: | `DeskDebugPanels.swift` | Finished body Desk diagnostics, read once opened |

struct DeskDebugPanels: View {
    @Environment(AppModel.self) private var appModel
    let agentDisplayName: String
    @State private var memo = PanelMemo()
    @State private var open = false
    private var session: FacePageSession { appModel.pageSessions.page("cognition/desk-debug") }
    private var diagnostics: DeskDiagnosticsFace? { appModel.face.slot(.deskDiagnostics).value(as: DeskDiagnosticsFace.self) }

    private struct CacheKey: Equatable {
        let rows: [PartFace.Row]
    }

    private struct CachedPanels {
        let key: CacheKey
        let face: PartFace
    }

    @MainActor
    private final class PanelMemo {
        var cached: CachedPanels?
    }

    private static func build(key: CacheKey) -> CachedPanels {
        var sections: [PartFace.Section] = []
        for row in key.rows {
            guard let text = row.detail else { continue }
            let block = PartFace.Block(key: row.id,
                text: text.utf8.count <= PartFace.Block.inlineByteLimit ? text : nil,
                format: "code", copy: true, revision: SHA256Hex.of(utf8: text))
            sections.append(.init(id: row.id, title: row.title, rows: [], folded: true, block: block))
        }
        return CachedPanels(key: key, face: PartFace(sections: sections))
    }

    private func panels(for rows: [PartFace.Row]) -> CachedPanels {
        let key = CacheKey(rows: rows)
        if let current = memo.cached, current.key == key { return current }
        let built = Self.build(key: key)
        memo.cached = built
        return built
    }

    var body: some View {
        DisclosureGroup(agentDisplayName + "'s Desk (debug)", isExpanded: $open) { if open { reading } }
            .font(ShellType.caption)
    }

    @ViewBuilder private var reading: some View {
        let rows = diagnostics?.rows
        let activePanels: CachedPanels? = if let rows { panels(for: rows) } else { clearMemo() }
        Group {
            FaceReadStatus(state: diagnostics?.state)
            if let panels = activePanels {
                let door = ClosureFaceDoor(open: { _ in }, waitingOn: "Desk debug", read: { request in
                    guard let text = panels.key.rows.first(where: { $0.id == request.key && $0.detail != nil })?.detail,
                          request.revision == SHA256Hex.of(utf8: text) else {
                        throw PartCallError(code: "desk_debug_changed", message: "Desk debug output changed. Open it again.")
                    }
                    return text
                }, perform: { _ in
                    .interrupted(WireFailure(code: "desk_debug_read_only", message: "Desk debug output has no write command.",
                                             cause: nil, effects: .none))
                })
                FaceView(face: panels.face, door: door, session: session)
            }
        }
        .modifier(FaceObservation(demand: .key(.deskDiagnostics)))
    }

    private func clearMemo() -> CachedPanels? {
        memo.cached = nil
        return nil
    }
}
