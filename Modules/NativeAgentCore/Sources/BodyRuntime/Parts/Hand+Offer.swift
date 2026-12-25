import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Hand+Offer.swift` | When the agent's own call is refused the way a lesson is about, and that lesson has not helped or stood beside it in this very turn, the receipt offers once in the turn to make the lesson a hand: the exact ability.save call, begun from the last call of that act that worked and the refused one. Never for a failure of the world |

extension Hand {
    static let offered = "hand_offer"

    static func offering(_ receipt: JSONValue, input: [String: JSONValue], turn: Turn, dataRoot: URL?) async -> JSONValue {
        guard let dataRoot, var fields = receipt.objectValue, input["script"] ?? .null == .null,
              !turn.untrustedSteering, turn.doorPreview == nil, TurnAssembly.isAgentItself(turn) else { return receipt }
        do {
            var proofs: [String: KnowHow.Proof]?
            guard let steps = input["actions"]?.arrayValue, let rows = fields["receipts"]?.arrayValue else {
                guard let offer = try await offer(input, refused: receipt, proofs: &proofs, turn: turn, dataRoot: dataRoot) else { return receipt }
                fields[offered] = offer
                return .object(fields)
            }
            for row in rows {
                guard let sent = ReceiptSteps.request(row.objectValue?["step"], in: steps),
                      let offer = try await offer(sent, refused: row, proofs: &proofs, turn: turn, dataRoot: dataRoot) else { continue }
                fields[offered] = offer
                return .object(fields)
            }
        } catch { ModuleLog.app("[hand] The offer to make a lesson a hand could not be read: %@", error.localizedDescription) }
        return receipt
    }

    static func personDecides(_ receipt: JSONValue) -> Bool {
        let fields = receipt.objectValue ?? [:]
        return [fields, fields["result"]?.objectValue ?? [:]].contains {
            $0["status"] == .string("needs_person") || $0["remedy"]?.objectValue?["kind"] == .string("person_decides")
                || AppToolExecutor.doorFloorReasons.contains(JSONValue.trimmedScalarTextOrEmpty($0["reason"]))
        }
    }

    private static func offer(_ sent: [String: JSONValue], refused receipt: JSONValue, proofs held: inout [String: KnowHow.Proof]?,
                              turn: Turn, dataRoot: URL) async throws -> JSONValue? {
        let call = ToolNameAliases.doorCall("app", sent)
        guard ChatToolOutcome.refusedOverTheCall(receipt), let code = KnowHow.missed(receipt), let verb = call["action"]?.stringValue.map(ToolNameAliases.actionKey),
              try refusal(verb) == nil, try at(verb, root: dataRoot) == nil else { return nil }
        let failure = KnowHow.Failure(act: verb, code: code)
        let beside = Set(turn.lessons.map { String($0.prefix { $0 != "@" }) })
        if held == nil { held = try await KnowHow.proofs(dataRoot: dataRoot, through: Date()) }
        guard let proofs = held else { return nil }
        let known = proofs.values.filter { $0.failure == failure && ($0.helped == false || beside.contains($0.lesson)) }.sorted { $0.lesson < $1.lesson }
        var lessons = known.map(\.lesson)
        if lessons.isEmpty, !beside.isEmpty {
            lessons = try await MemoryStore.resolvedOwner(dataRoot: dataRoot).listMemory(kind: nil).filter { record in
                let id = MemoryStorage.contextRecordID(record.id)
                return beside.contains(id) && proofs[id] == nil && KnowHow.acts(in: record).contains(verb)
            }.map { MemoryStorage.contextRecordID($0.id) }.sorted()
        }
        guard !lessons.isEmpty else { return nil }
        let times = max(lessons.count, known.map { $0.earlier + 1 }.max() ?? 0)
        let good = try await TurnTracePersistLane(dataRootOverride: dataRoot).keptCalls(of: verb, limit: 1, bytes: 512 * 1024, since: nil, through: nil, sessionID: nil)
            .calls.first.map { JSONValue.object($0.args) }
        let wrote = MacInjectionArgRedaction.redacted(tool: "app", input: call, turn: turn)["args"] ?? .object([:])
        func shown(_ args: JSONValue) throws -> String {
            try TurnTraceRedactor.redactValue(args).serialize(pretty: false)
                .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        }
        let refused = try shown(wrote), worked = try good.map { ", worked = " + (try shown($0)) } ?? ""
        let body = """
            async function run({ verb, ...args }) {
              const refused = \(refused)\(worked);
              return app.\(verb)(args);
            }
            """
        let words = known.first.map { ". " + $0.words } ?? ""
        return .object(["why": .string("I have written this down \(times == 1 ? "once" : "\(times) times") and it still happens\(words). "
                + "This makes it how my hand moves: before the return, put right in args what the lesson is about (refused is what I just sent, "
                + "worked the last call of it that landed, when there is one); once it is kept, \(verb) goes through it whenever I call it."),
            "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("ability.save"), "args": .object([
                "id": .string("hand-" + AbilityStore.normalizedID(verb.replacingOccurrences(of: "_", with: "-"))),
                "description": .string("Puts right my own calls of \(verb) that were refused with \(code)."),
                "answers": .object([verb: AbilityStore.hand]),
                "learned": .object(["lessons": .array(lessons.map(JSONValue.string)), "failure": .string(code)]),
                "code": .string(body)])])])])
    }
}
