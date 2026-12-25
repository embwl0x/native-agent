import Foundation
// Blueprint: | `WorkPaneFace.swift` | Shared Work pages: Steps, Screen, what can be done with one Make version, and the Sense leaf |

public enum WorkPaneFace {
    public static func make(_ version: FaceMakeVersion, project: String? = nil, noFile: String? = nil, unsaved: Bool = false,
                            alone: Bool = false) -> PartFace {
        let args: [String: PartFace.Value] = ["reference": .string(version.reference), "version": .string(version.version)]
        func act(_ id: String, _ label: String, _ call: String, role: PartFace.Action.Role? = nil, needsFile: Bool = false) -> PartFace.Row {
            .init(id: id, title: label, actions: [.init(id: id, label: label, role: role, call: .init(call, args),
                                                    unavailable: needsFile ? noFile : nil)])
        }
        var rows = unsaved ? [act("again-save", "Save my change again", "savePieceAgain")] : []
        if let project { rows.append(act("use", "Save to " + project, "exportMake", role: .primary, needsFile: true)) }
        rows += [act("save-as", "Save as…", "saveMakeAs", role: project == nil ? .primary : nil, needsFile: true),
                 act("ask", "Ask about this", "askMake"), act("copy", "Copy", "copyMake", needsFile: true)]
        if version.makesAgain == true {
            rows.append(act("again", "Try again", "make_again"))
            if alone { rows.append(act("alone", "Go on with the words alone", "makeFromWords")) }
            rows.append(act("variations", "Variations", "makeVariations"))
        }
        return PartFace(sections: [.init(id: "acts", style: .flow, rows: rows)])
    }

    public static func sense(_ presentation: SenseViewFace) -> PartFace {
        guard presentation.state == .ready else { return PartFace(sections: []) }
        guard let id = presentation.senseID, presentation.html != nil, let revision = presentation.revision else {
            return PartFace(sections: [.init(id: "sense", style: .note, rows: [
                .init(id: "empty", title: "I don’t have a sense view open.", tone: .quiet),
            ])])
        }
        return PartFace(title: presentation.title, sections: [.init(id: "sense", rows: [],
            block: .init(kind: "leaf", key: "sense-view", revision: revision, leaf: "web", ref: id,
                         alt: presentation.title ?? "Sense"))])
    }

    public static func stepsLine(_ turn: TurnFace?) -> String {
        guard let turn else { return "Checking my progress…" }
        if turn.isRunning { return turn.liveLine ?? "Working" }
        if turn.phase == .waitingOnPerson { return turn.steps.isEmpty ? "I'm waiting on you." : "I'm waiting on you. Here's what I did." }
        return turn.steps.isEmpty ? "When I'm working on something, my steps show up here." : "Here's what I did last time."
    }

    public static func steps(_ steps: [TurnFace.Step]) -> PartFace {
        let rows = steps.map { step in
            let (status, tone) = PartFace.stepStatus(step)
            let titled = step.isRunning || step.disposition != nil
            return PartFace.Row(id: step.id, title: titled ? step.title ?? step.text : step.text,
                                detail: !step.isRunning && step.disposition != nil ? status : nil,
                                tone: tone, open: step.link,
                                running: step.isRunning ? true : nil)
        }
        return PartFace(sections: [.init(id: "steps", style: .list, rows: rows)])
    }

    public static func screen(_ preview: TurnFace.Preview) -> PartFace {
        var rows = [PartFace.Row(id: "caption", title: preview.caption)]
        if preview.imageData != nil {
            rows.append(.init(id: "privacy", title: "Secure fields are painted out, and this picture is not saved.", tone: .quiet))
        } else if preview.readText != nil {
            rows.append(.init(id: "privacy", title: "The first screenful of the returned read. Secure field values are hidden; this preview is not saved.",
                              tone: .quiet))
        }
        return PartFace(sections: [.init(id: "screen", style: .note, rows: rows)])
    }
}
