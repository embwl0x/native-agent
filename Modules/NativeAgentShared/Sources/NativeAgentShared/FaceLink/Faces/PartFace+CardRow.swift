// Blueprint: | `PartFace+CardRow.swift` | Card row projection from a published page |

extension PartFace.Row {
    public var cardAnswers: [PartFace.Action]? {
        let answers = (actions ?? []).filter { $0.aside != true && $0.call?.action != "inbox.open_on_mac" }.map { action in
            action.role == .destructive ? PartFace.Action(id: action.id, label: action.label, doors: action.doors, call: action.call,
                open: action.open, unavailable: action.unavailable, confirm: action.confirm) : action
        }
        return answers.isEmpty ? nil : answers
    }
}
