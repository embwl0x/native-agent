import Foundation
import NativeAgentShared
// Blueprint: | `PartFaces+Marks.swift` | What a page's calls carry to a renderer from the body's catalog: every call a snapshot holds (its face's, levers' and key levers' row actions, controls, cells, children, form submits, reads and asks) loses any `plain`, `looks` or `grants` it arrived with, and a row action's, control's or submit's call is marked again only by the body's catalog answer (`Authority`): `plain` when it carries no authority, `looks` when it only reads, which is what lets a row's own press run it (`FaceRowAct.deed`), `grants` when what it sets is something the agent may do, see or keep, which is what keeps its control on the saved reading (`FacePageSession.drawn`); with no answer installed a control is marked `grants` and nothing else is; a drawing's handles take their controls' marked calls |

extension PartFaces {
    public struct Mark: Sendable {
        public let carries: Bool
        public let looks: Bool
        public let grants: Bool
        public init(carries: Bool, looks: Bool, grants: Bool) { self.carries = carries; self.looks = looks; self.grants = grants }
    }
    public typealias Authority = @Sendable (PartFace.Call) -> Mark

    nonisolated static func marked(_ snapshot: PartFaceSnapshot, _ authority: Authority?) -> PartFaceSnapshot {
        var marked = PartFaceSnapshot(part: snapshot.part, version: snapshot.version, sourceEpoch: snapshot.sourceEpoch, status: snapshot.status,
            face: snapshot.face.map { Self.marked($0, authority) }, error: snapshot.error, owed: snapshot.owed,
            levers: snapshot.levers.map { Self.marked($0, authority) }, keyLevers: snapshot.keyLevers.map { Self.marked($0, authority) },
            pageRevision: snapshot.pageRevision, presentingTurn: snapshot.presentingTurn, leaving: snapshot.leaving, glass: snapshot.glass,
            host: snapshot.host)
        marked.readingSources = snapshot.readingSources
        return marked
    }

    nonisolated static func marked(_ face: PartFace, _ authority: Authority?) -> PartFace {
        var face = face
        face.sections = marked(face.sections, authority)
        return face.bindingHandles()
    }

    nonisolated static func marked(_ sections: [PartFace.Section], _ authority: Authority?) -> [PartFace.Section] {
        sections.map { section in
            var section = section
            section.rows = section.rows.map { marked($0, authority) }
            let submit = section.block?.submit?.map { marked($0, authority) }
            let read = unmarked(section.block?.read)
            section.block?.submit = submit
            section.block?.read = read
            return section
        }
    }

    private nonisolated static func marked(_ row: PartFace.Row, _ authority: Authority?) -> PartFace.Row {
        var row = row
        row.actions = row.actions?.map { marked($0, authority) }
        var call = row.control?.call.map { marked($0, authority) }
        if authority == nil { call?.grants = true }
        row.control?.call = call
        row.rows = row.rows?.map { marked($0, authority) }
        row.read = unmarked(row.read)
        let asked = unmarked(row.ask?.call)
        row.ask?.call = asked
        return row
    }

    private nonisolated static func marked(_ action: PartFace.Action, _ authority: Authority?) -> PartFace.Action {
        PartFace.Action(id: action.id, label: action.label, role: action.role, doors: action.doors,
                        call: action.call.map { marked($0, authority) }, open: action.open, unavailable: action.unavailable, aside: action.aside,
                        confirm: action.confirm)
    }

    private nonisolated static func marked(_ call: PartFace.Call, _ authority: Authority?) -> PartFace.Call {
        var call = call
        call.plain = nil
        call.looks = nil
        call.grants = nil
        guard let mark = call.action == readAgain ? Mark(carries: false, looks: true, grants: false) : authority?(call) else { return call }
        if !mark.carries { call.plain = true }
        if mark.looks { call.looks = true }
        if mark.grants { call.grants = true }
        return call
    }

    private nonisolated static func unmarked(_ call: PartFace.Call?) -> PartFace.Call? {
        call.map { marked($0, nil) }
    }
}
