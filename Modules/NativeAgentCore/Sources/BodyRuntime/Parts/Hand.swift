import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `Hand.swift` | A hand is an ability that answers one of the body's own verbs: which verbs may have one, which hand stands before each, the lessons it carries and the failures it is about |

struct Hand: Sendable {
    let id: String
    let name: String
    let version: String
    let verb: String
    let entry: String
    let does: String
    let lessons: Set<String>
    let codes: Set<String>
    let since: String?

    static let failed = "hand_failed"

    var mark: String { id + "@" + version.prefix(12) }

    static func entries(in answers: JSONValue?) -> [String] {
        (answers?.objectValue ?? [:]).filter { $0.value == AbilityStore.hand }.keys.sorted()
    }

    static func standing(_ records: [ToolRecord]) throws -> [String: Hand] {
        let hands = try records.flatMap { row -> [Hand] in
            try entries(in: row.fields["answers"]).compactMap { try Hand(row, entry: $0) }
        }
        return Dictionary(hands.sorted { ($0.since ?? "", $0.id) < ($1.since ?? "", $1.id) }.map { ($0.verb, $0) },
                          uniquingKeysWith: { first, _ in first })
    }

    private init?(_ row: ToolRecord, entry: String) throws {
        let verb = ToolNameAliases.actionKey(entry)
        guard let version = row.codeFingerprint, try Self.refusal(verb) == nil else { return nil }
        let learned = row.fields["learned"]?.objectValue?["declared"]?.objectValue ?? [:]
        id = row.id
        name = row.name
        self.version = version
        self.verb = verb
        self.entry = entry
        does = AppActions.firstSentence(row.description)
        lessons = Set(JSONValue.stringArray(learned["lessons"]).map(MemoryStorage.contextRecordID))
        codes = Set(JSONValue.stringArray(learned["failures"]) + [learned["failure"]?.stringValue].compactMap { $0 })
        since = row.fields["promotedAt"]?.stringValue ?? row.fields["enabledAt"]?.stringValue ?? row.updatedAt
    }

    var standing: JSONValue {
        .object(["id": .string(id), "name": .string(name), "does": .string(does),
            "note": .string("My hand stands before \(verb): I call it as always and the hand runs."),
            "read": .object(["action": .string("ability.read"), "args": .object(["id": .string(id)])])])
    }

    static func at(_ verb: String, root: URL) throws -> Hand? {
        try ToolDispatcher.checkedAuthoredCatalog(dataRoot: root).get().hands[ToolNameAliases.actionKey(verb)]
    }

    var taken: String {
        "My hand \(name) (\(id)) already stands before \(verb), and one verb has one hand. Revise that one with ability.save, or lift it first with ability.disable {id:\"\(id)\"}."
    }

    static func bodyAction(_ verb: String) throws -> AppAction? {
        let key = ToolNameAliases.actionKey(verb)
        return try AppActions.seedActions.first { $0.id == key }
    }

    static func refusal(_ verb: String) throws -> String? {
        guard let action = try bodyAction(verb) else { return "\(verb) is not one of the body's own actions" }
        if action.id.hasPrefix("ability.") || ["find", "result.page", "context.expand"].contains(action.id) {
            return "\(action.id) is how a hand is read, turned over and lifted"
        }
        if action.isPersonOwned || action.isCard || action.tool == "inbox" && !action.read { return "\(action.id) belongs to the user" }
        if action.binding.lifecycle != nil || AppRelaunch.receiptTool("app", action: action.id) != nil {
            return "\(action.id) changes what the app or an ability is"
        }
        if let secret = action.secretArgs.first { return "\(action.id) takes a key or token as \(secret), and an ability's input never does" }
        if action.argSpecs.contains(where: { $0.names.contains("verb") }) { return "\(action.id) has an argument named verb, the name a hand's own input uses" }
        return nil
    }
}
