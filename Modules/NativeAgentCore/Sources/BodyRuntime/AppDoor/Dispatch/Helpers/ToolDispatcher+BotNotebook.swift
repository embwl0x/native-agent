import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+BotNotebook.swift` | Notes for a helper's notebook, refused only in a turn an untrusted agent steers; a note longer than asked is kept and the answer says so |

extension ToolDispatcher {
    func standingBotLearn(turn: Turn, args: BotLearnArgs, definitions: BotDefinitionStore,
                          progress: BotCallProgress) throws -> JSONValue {
        let (helper, assignment, edit) = try botLearning(args, turn: turn)
        progress.writeStarted = true
        let notes = try definitions.notebook(helper, edit, learnedUnder: assignment).notebook ?? []
        let said = ["Kept. Your notebook holds \(notes.count) notes and is in front of you every time you work.", botNoteLong(args.text)]
        return try BotLearned(detail: said.compactMap { $0 }.joined(separator: " "), noteCount: notes.count).answer(status: "ok")
    }
}

func botLearning(_ args: BotLearnArgs, turn: Turn) throws -> (helper: UUID, assignment: Int, edit: BotNotebookEdit) {
    guard let helper = turn.workingHelper else {
        throw ToolFailureError("""
            Nothing was kept: bot.learn keeps a note in a helper's own notebook, and only a helper at work calls it. To give a helper a \
            note, use bot.update with fields.notebook.
            """, effects: .none, code: "not_a_helper")
    }
    try botNotebookUnsteered(turn: turn)
    let note = try botNote(args.text, field: "text")
    return (helper.id, helper.briefVersion, .keep(note, run: turn.run, conversation: turn.session))
}

func botNotebookEdit(_ settings: BotSettingsFields, turn: Turn) throws -> BotNotebookEdit? {
    guard let text = settings.notebook else { return nil }
    guard turn.workingHelper == nil else {
        throw ToolFailureError("""
            Nothing changed: fields.notebook is how the agent writes a helper's notebook. A helper at work keeps its own notes with bot.learn.
            """, argumentPath: "$.fields.notebook", effects: .none,
            nextCall: ToolFailureError.call("app", ["action": .string("bot.learn"), "args": .object(["text": .string("<what you learned>")])]),
            code: "helper_keeps_its_own")
    }
    try botNotebookUnsteered(turn: turn)
    if text.isEmpty { return .clear }
    let note = try botNote(text, field: "fields.notebook")
    return .keep(note, run: turn.run, conversation: turn.session)
}

private func botNotebookUnsteered(turn: Turn) throws {
    guard !turn.untrustedSteering else {
        throw ToolFailureError("""
            Nothing was kept: an agent the user has not trusted steers this turn, and a helper's notebook keeps nothing from such a turn. \
            Try again from a conversation it is not steering.
            """, effects: .none, code: "steered_turn")
    }
}

func botNote(_ text: String?, field: String) throws -> String {
    let note = try botString(text, field: field).trimmingCharacters(in: .whitespacesAndNewlines)
    guard note.count <= BotDefinition.longestNote else {
        throw botArgumentError("I can’t fit this note (\(note.count) characters) with its date in the notebook.",
            field: field, accepted: "A nonblank note of at most \(BotDefinition.longestNote) characters.")
    }
    return note
}

func botNoteLong(_ text: String?) -> String? {
    let count = text?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0
    return count <= BotDefinition.noteBound ? nil
        : "This note has \(count) characters where \(BotDefinition.noteBound) are asked for; I kept it whole, and it pushes older notes out sooner."
}
