import SwiftUI
// Blueprint: | `FaceLit.swift` | `FaceLit`: the row a link or the page's own line went to glows once, in the ink of what waits on the user, and dims; `FaceSought`, what is gone to: a row by its id, a setting by the row whose call sets it (`row(setting:)`, for a door that draws it elsewhere); and `line(to:in:)`, the drawn line that holds it and the lines it stands beneath |

struct FaceLit: ViewModifier {
    let item: FaceItemID
    let session: FacePageSession
    @Environment(\.faceStyle) private var style
    @State private var glow = 0.0

    func body(content: Content) -> some View {
        content
            .background { style.inks.needsYou.opacity(0.2 * glow) }
            .onChange(of: session[lit: item], initial: true) { _, lit in
                guard lit else { return }
                withAnimation(NativeAgentMotion.quickCurve) { glow = 1 } completion: {
                    withAnimation(NativeAgentMotion.dimCurve) { glow = 0 }
                    if session[lit: item] { session.light(nil) }
                }
            }
    }
}

enum FaceSought: Equatable {
    case row(String), setting(String)

    func names(_ row: PartFace.Row) -> Bool {
        switch self {
        case .row(let id): row.id == id
        case .setting(let id):
            ([row.control?.call] + (row.actions ?? []).map(\.call)).contains { $0?.action == "setting.set" && $0?.args["setting"] == .string(id) }
        }
    }
}

public extension PartFace {
    func row(setting id: String) -> Row? { allRows.first(where: FaceSought.setting(id).names) }
}

extension PartFaceSnapshot {
    func lacks(_ sought: FaceSought) -> Bool {
        let sections = (drawnFace?.sections ?? []) + (levers ?? []) + (keyLevers ?? [])
        return !sections.contains { section in
            section.line(to: sought, in: section.id) != nil || section.containsRow { $0.running == true }
        }
    }
}

extension PartFace.Section {
    func line(to sought: FaceSought, in section: String? = nil) -> (above: [String], row: String)? {
        func walk(_ rows: [PartFace.Row], _ above: [String]) -> (above: [String], row: String)? {
            for row in rows {
                if sought.names(row) || row.group.contains(where: sought.names) { return (above, row.id) }
                if let found = walk(row.beneath, above + [row.id]) { return found }
            }
            return nil
        }
        if let section, sought == .row(section) { return rows.first.map { ([], $0.id) } }
        return walk(rows, [])
    }
}
