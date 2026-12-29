import Foundation
import DeskCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+ClosingWords.swift` | The one judge of `say`: whether the words sent beside a call, or returned by its script, stand on what came back, and the words a round closes with when every call in it has some that do |

extension TurnEngine {
    nonisolated static func judgingSay(_ result: JSONValue, call: PreparedToolCall, turn: Turn) async -> JSONValue {
        guard call.internalName == "app", case .object(var fields) = result, fields["said"] == nil else { return result }
        let value = call.dispatchInput["script"]?.trimmedString == nil ? nil : fields["returned"]?.objectValue?["say"]
        let returned: String?
        if let value, value.objectValue != nil {
            do {
                let edge = try AnswerEdge(value.decodedExactly(as: AnswerEdge.Form.self))
                guard edge.labels.allSatisfy({ TurnTraceRedactor.redactText($0) == $0 }) else {
                    return refusedSay("a label reads as a secret", fields)
                }
                returned = edge.words
            } catch {
                let reason = (error as? JSONValue.ShapeError)?.description ?? error.localizedDescription
                return refusedSay("check the whole-number conditions: " + TurnTraceRedactor.redactText(reason), fields)
            }
        } else if let value, value != .null, value.stringValue == nil {
            return refusedSay("return say as words or a whole-number calculation", fields)
        } else {
            returned = value?.nonemptyString
        }
        guard let words = returned ?? ToolNameAliases.sayWords("app", input: call.dispatchInput) else { return result }
        let because = await unsaid(words, after: fields, call: call.dispatchInput, returned: returned != nil, turn: turn)
        var said: [String: JSONValue] = ["stands": .bool(because == nil)]
        said[because == nil ? "words" : "because"] = .string(because ?? words.trimmingCharacters(in: .whitespacesAndNewlines))
        if because == nil, returned != nil, fields["returned"]?.objectValue?["readOn"] == .bool(true) {
            said["readOn"] = .bool(true)
        }
        fields["said"] = .object(said)
        return .object(fields)
    }

    private nonisolated static func refusedSay(_ reason: String, _ result: [String: JSONValue]) -> JSONValue {
        var fields = result
        fields["said"] = .object(["stands": .bool(false), "because": .string(reason)])
        return .object(fields)
    }

    nonisolated static func closingWords(_ results: [JSONValue?]) -> String? {
        let words = results.compactMap { standingWords($0) }
        return words.isEmpty || words.count < results.count ? nil : words.joined(separator: "\n\n")
    }

    nonisolated static func standingWords(_ result: JSONValue?) -> String? {
        guard let said = result?.objectValue?["said"]?.objectValue, said["stands"] == .bool(true) else { return nil }
        return said["words"]?.stringValue
    }

    private nonisolated static func unsaid(_ words: String, after fields: [String: JSONValue], call: [String: JSONValue],
                                           returned: Bool, turn: Turn) async -> String? {
        let rows = rowsRun(fields, call: call)
        if call["preview"] == .bool(true) || isPreview(fields) || rows.contains(where: isPreview) { return "this was a preview" }
        let script = call["script"]?.trimmedString != nil, list = (call["actions"] ?? .null) != .null
        guard !Task.isCancelled, landed(fields), !script || fields["status"] == .string("ok") && fields["execution"] == .string("executed"),
              list ? rows.count == call["actions"]?.arrayValue?.count && rows.allSatisfy({ landed($0) && whole($0) }) : rows.allSatisfy(rowLanded)
        else { return "not everything landed" }
        if !returned {
            guard whole(fields) else { return "what came back holds more than the words knew" }
            guard ([fields] + rows).allSatisfy({ $0["read_only"] != .bool(false) || ActDid(in: $0) != nil }) else { return "a change is not confirmed by its receipt: answer from what it says" }
            guard ActDid.inOrder(.object(fields)).contains(where: { $0 != .looked }) else { return "it only read: answer from what it shows" }
            guard !leavesReading(.object(fields)) else { return "it read on after its change: answer from what that shows" }
        }
        if AppToolExecutor.doorFinal(.object(fields)) || rows.contains(where: { AppToolExecutor.doorFinal(.object($0)) }) {
            let final = rows.first { $0["irreversible"] == .bool(true) } ?? fields
            let name = JSONValue.trimmedScalarTextOrEmpty(final["call"] ?? final["action"])
            return (name.isEmpty ? "what it did" : name) + " cannot be undone"
        }
        if let session = turn.verifiedSessionID ?? turn.session, let arrival = await ChatTurnSteering.shared.waitingArrival(in: session) {
            return "a \(arrival.subject) arrived"
        }
        if words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "the words came out blank" }
        if words.utf8.count > ProviderToolResultPage.defaultMaxUTF8Bytes { return "the words are longer than one result page: answer from the result" }
        if TurnTraceRedactor.redactText(words) != words { return "the words carry what reads as a secret: answer from the result" }
        return dispatchCancelSignalled(turn.cancelFlagPath) ? "the turn was stopped" : nil
    }

    private nonisolated static func rowsRun(_ fields: [String: JSONValue], call: [String: JSONValue]) -> [[String: JSONValue]] {
        if (call["actions"] ?? .null) != .null { return fields["receipts"]?.arrayValue?.compactMap(\.objectValue) ?? [] }
        if call["script"]?.trimmedString != nil { return fields["calls"]?.arrayValue?.compactMap(\.objectValue) ?? [] }
        let ability = [fields, fields["result"]?.objectValue ?? [:]].first { $0["ability_run"] != nil }
        return ability?["calls"]?.arrayValue?.compactMap(\.objectValue) ?? []
    }

    private nonisolated static func isPreview(_ fields: [String: JSONValue]) -> Bool {
        fields["preview"] == .bool(true) || fields["execution"] == .string("preview") || fields["status"] == .string("preview")
    }

    private nonisolated static func rowLanded(_ row: [String: JSONValue]) -> Bool {
        row["status"] == .string("ok") && row["would_card"] != .bool(true)
            && (row["card_id"] ?? .null) == .null && (row["side_effects"] ?? .null) == .null
    }

    private nonisolated static func landed(_ fields: [String: JSONValue]) -> Bool {
        let receipt = JSONValue.object(fields), reply = ToolResult(receipt)
        return ["stopped", "error", "handed_back", "needs_me", "continuation"].allSatisfy { (fields[$0] ?? .null) == .null }
            && reply.outcome == .succeeded && !reply.isOpen && !ChatToolOutcome.neverRan(receipt) && !ChatToolOutcome.effectsUnknown(receipt)
            && reply.effects != .partial && fields["partial"] != .bool(true) && !ChatToolOutcome.isWaitingOnPerson(receipt)
            && !ChatToolOutcome.permissionCardIsUp(receipt)
    }

    private nonisolated static func whole(_ fields: [String: JSONValue]) -> Bool {
        let body = fields["result"]?.objectValue ?? [:]
        return (fields["remedy"] ?? .null) == .null && [fields, body].allSatisfy { part in
            !ToolResult.cutShort(part) && part["timed_out"] != .bool(true) && (part["exit_code"]?.integerValue ?? 0) == 0
                && ["needs_me", "error", "stopped", "stopped_at", "card_id"].allSatisfy { (part[$0] ?? .null) == .null }
                && part["attachments"]?.arrayValue?.isEmpty != false
                && part["needCards"]?.arrayValue?.contains { $0.objectValue?["status"] == .string("filed") } != true
                && [JSONValue.null, .array([])].contains(part["side_effects"]?.objectValue?["notes_raised"] ?? .null)
        }
    }
}
