import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+BotNotebook.swift` | Determine notebook writing access for helper instructions and check it again when writing |

extension ToolDispatcher {
    func standingBotLearn(turn: Turn, surface: String, args: BotLearnArgs, definitions: BotDefinitionStore,
                          progress: BotCallProgress) throws -> JSONValue {
        let (helper, assignment, edit) = try botLearning(args, turn: turn, surface: surface)
        progress.writeStarted = true
        let notes = try definitions.notebook(helper, edit, learnedUnder: assignment).notebook ?? []
        return .object(["status": .string("ok"), "operation": .string("learned"), "notes": .int(Int64(notes.count)),
            "detail": .string("Kept. Your notebook holds \(notes.count) notes and is in front of you every time you work.")])
    }
}

func botLearning(_ args: BotLearnArgs, turn: Turn, surface: String) throws -> (helper: UUID, assignment: Int, edit: BotNotebookEdit) {
    guard let helper = turn.workingHelper else {
        throw ToolFailureError("""
            Nothing was kept: bot.learn keeps a note in a helper's own notebook, and only a helper at work calls it. To give a helper a \
            note, use bot.update with fields.notebook.
            """, effects: .none, code: "not_a_helper")
    }
    try botNotebookUnsteered(turn: turn, surface: surface)
    let note = try botNote(args.text, field: "text")
    return (helper.id, helper.briefVersion, .keep(note, run: turn.run, conversation: turn.session))
}

func botNotebookEdit(_ settings: BotSettingsFields, turn: Turn, surface: String) throws -> BotNotebookEdit? {
    guard let text = settings.notebook else { return nil }
    guard turn.workingHelper == nil else {
        throw ToolFailureError("""
            Nothing changed: fields.notebook is how the agent writes a helper's notebook. A helper at work keeps its own notes with bot.learn.
            """, argumentPath: "$.fields.notebook", effects: .none,
            nextCall: ToolFailureError.call("app", ["action": .string("bot.learn"), "args": .object(["text": .string("<what you learned>")])]),
            code: "helper_keeps_its_own")
    }
    try botNotebookUnsteered(turn: turn, surface: surface)
    if text.isEmpty { return .clear }
    let note = try botNote(text, field: "fields.notebook")
    return .keep(note, run: turn.run, conversation: turn.session)
}

func botNotebookWritable(turn: Turn, surface: String) -> Bool {
    let steer = PeerDataTaint.carried(turn: turn, surface: surface)
    return steer.sources.isEmpty && steer.elevated.isEmpty
}

func botNotebookUnsteered(turn: Turn, surface: String) throws {
    guard botNotebookWritable(turn: turn, surface: surface) else {
        throw ToolFailureError("""
            Nothing was kept: this turn carries another agent's steering, and a helper's notebook keeps only what came from work no other \
            agent steered. Try again from a conversation no other agent is steering.
            """, effects: .none, code: "steered_turn")
    }
}

func botNote(_ text: String?, field: String) throws -> String {
    let note = try botString(text, field: field).trimmingCharacters(in: .whitespacesAndNewlines)
    guard note.count <= BotDefinition.noteBound else {
        throw botArgumentError("""
            A note holds at most \(BotDefinition.noteBound) characters and this one has \(note.count). Keep what would make the next run \
            better in a sentence or two.
            """, field: field, accepted: "A nonblank note of at most \(BotDefinition.noteBound) characters.")
    }
    return note
}
