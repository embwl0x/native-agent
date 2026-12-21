import Foundation
import NativeAgentShared
// Blueprint: | `PartFaces+Marks.swift` | The one mark a page's calls carry to a renderer: every call a snapshot holds (its face's, levers' and key levers' row actions, controls, cells, children, form submits, reads and asks) loses any `plain` it arrived with, and a row action's, control's or submit's call is marked `plain` again only when the body's catalog answer (`Authority`) says it carries no authority; with no answer installed nothing is marked |

extension PartFaces {
    nonisolated static func marked(_ snapshot: PartFaceSnapshot, _ authority: Authority?) -> PartFaceSnapshot {
        var marked = PartFaceSnapshot(part: snapshot.part, version: snapshot.version, sourceEpoch: snapshot.sourceEpoch, status: snapshot.status,
            face: snapshot.face.map { Self.marked($0, authority) }, error: snapshot.error, owed: snapshot.owed,
            levers: snapshot.levers.map { Self.marked($0, authority) }, keyLevers: snapshot.keyLevers.map { Self.marked($0, authority) },
            pageRevision: snapshot.pageRevision, presentingTurn: snapshot.presentingTurn, leaving: snapshot.leaving, glass: snapshot.glass)
        marked.readingSources = snapshot.readingSources
        return marked
    }

    nonisolated static func marked(_ face: PartFace, _ authority: Authority?) -> PartFace {
        var face = face
        face.sections = marked(face.sections, authority)
        return face
    }

    nonisolated static func marked(_ sections: [PartFace.Section], _ authority: Authority?) -> [PartFace.Section] {
        sections.map { section in
            var section = section
            section.rows = section.rows.map { marked($0, authority) }
            let submit = section.block?.submit?.map { marked($0, authority) }
            section.block?.submit = submit
            section.block?.read?.plain = nil
            return section
        }
    }

    private nonisolated static func marked(_ row: PartFace.Row, _ authority: Authority?) -> PartFace.Row {
        var row = row
        row.actions = row.actions?.map { marked($0, authority) }
        let call = row.control?.call.map { marked($0, authority) }
        row.control?.call = call
        row.rows = row.rows?.map { marked($0, authority) }
        row.read?.plain = nil
        row.ask?.call?.plain = nil
        return row
    }

    private nonisolated static func marked(_ action: PartFace.Action, _ authority: Authority?) -> PartFace.Action {
        PartFace.Action(id: action.id, label: action.label, role: action.role, doors: action.doors,
                        call: action.call.map { marked($0, authority) }, open: action.open, unavailable: action.unavailable, aside: action.aside)
    }

    private nonisolated static func marked(_ call: PartFace.Call, _ authority: Authority?) -> PartFace.Call {
        var call = call
        call.plain = nil
        if let authority, !authority(call) { call.plain = true }
        return call
    }
}
