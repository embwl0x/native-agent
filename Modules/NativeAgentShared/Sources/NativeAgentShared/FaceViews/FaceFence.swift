import Foundation
// Blueprint: | `FaceFence.swift` | The gates on the house hand (`facePageKit`). `keepsMain`: what keeps main's drawing exactly, untouched by the house look: Trust, the Inbox, a single item's sheet and the approvals list; a protected form or a secret field's section, and any section holding such a row; a row that, under it or in its cells, opens an approval or carries an approve or reject answer or an ability's approval (by its id, its call's verb or an interaction card's answer). `staysPut`: what the house look may restyle but never rearrange, a row (or a section with such a row, or a form submit) carrying a destructive action, an action that neither calls nor opens, a control without a call, or an action's or control's call the body did not mark `plain` from its catalog (an unmarked call, the default, carries authority; a row's ask is the user's word to the agent and never counts). And what a row's own press may do: `follows`, an action that opens something or whose call the body marked `looks`, never a destructive one or one that stands aside; `capsule`, a flow row drawn as one button because it opens, follows, or is named for its act, so any other act is drawn as its own button beside the row's words |

public enum FaceFence {
    static let pages: Set<String> = ["trust", "inbox"]

    public static func keepsMain(page: String, item: String?, approvals: Bool) -> Bool {
        approvals || pages.contains(page) || item != nil
    }

    static func keepsMain(_ section: PartFace.Section) -> Bool {
        if let block = section.block, block.protected == true || (block.fields ?? []).contains(where: { $0.kind == "secret" }) {
            return true
        }
        return section.rows.contains { keepsMain($0) }
    }

    public static func keepsMain(_ row: PartFace.Row) -> Bool {
        row.containsRow { line in
            line.open?.hasPrefix("approval:") == true || (line.actions ?? []).contains(where: answers)
        }
    }

    private static func answers(_ action: PartFace.Action) -> Bool {
        let verb = action.call.flatMap { $0.action.split(separator: ".").last.map(String.init) }
        return action.open?.hasPrefix("approval:") == true || action.id == "act" || action.call?.action == "ability.keep"
            || action.id.hasPrefix("interaction_choice_")
            || InboxActionVocabulary.isApprovalDecision(InboxActionVocabulary.normalizedAction(action.id))
            || verb.map { InboxActionVocabulary.isApprovalDecision(InboxActionVocabulary.normalizedAction($0)) } == true
    }

    static func staysPut(_ section: PartFace.Section) -> Bool {
        (section.block?.submit ?? []).contains(where: weighs) || section.rows.contains { staysPut($0) }
    }

    static func staysPut(_ row: PartFace.Row) -> Bool {
        row.containsRow { line in
            line.open?.hasPrefix("approval:") == true
                || line.control.map { control in control.call.map(carries) ?? true } == true
                || (line.actions ?? []).contains(where: weighs)
        }
    }

    private static func weighs(_ action: PartFace.Action) -> Bool {
        if action.role == .destructive || action.open?.hasPrefix("approval:") == true { return true }
        if let call = action.call { return carries(call) }
        return action.open == nil
    }

    static func follows(_ action: PartFace.Action) -> Bool {
        action.role != .destructive && action.aside != true && (action.open != nil || action.call?.looks == true)
    }

    static func capsule(_ row: PartFace.Row, _ actions: [PartFace.Action]) -> Bool {
        row.open != nil || actions.isEmpty || actions.count == 1 && actions.allSatisfy { follows($0) || $0.label == row.title }
    }

    private static func carries(_ call: PartFace.Call) -> Bool {
        call.plain != true
    }
}
