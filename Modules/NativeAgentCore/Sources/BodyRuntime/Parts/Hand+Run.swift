import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `Hand+Run.swift` | One call answered by a hand: it gets the arguments as the agent wrote them, its own calls of the verb reach the body with the standing the call came with, and what it returns is the call's answer in the verb's own form; a hand that fails fails the call and names what lifts it |

extension Hand {
    enum Body: ToolInvocationPart { static let unset = false }

    final class Run: NativeAgentCore.TurnPart, ToolInvocationPart, Sendable {
        static let unset: Run? = nil
        let hand: Hand
        let wrote: [String: JSONValue]
        private let options: [String: JSONValue]
        private let caller: Turn
        private let body = Mutex<(input: [String: JSONValue], receipt: JSONValue)?>(nil)

        init(_ hand: Hand, call: [String: JSONValue], caller: Turn) {
            self.hand = hand
            wrote = call["args"]?.objectValue ?? [:]
            options = call.filter { !["action", "args", "preview"].contains($0.key) }
            self.caller = caller
        }

        static func inside(_ verb: String, turn: Turn) -> Bool {
            var run = turn[Run.self]
            while let current = run {
                if current.hand.verb == verb { return true }
                run = current.caller[Run.self]
            }
            return false
        }

        func reachingBody(_ call: [String: JSONValue], turn: Turn) -> (call: [String: JSONValue], turn: Turn) {
            var turn = turn
            turn.partID = caller.partID
            turn.abilityID = caller.abilityID
            turn.fileReach = caller.fileReach
            turn.reach = caller.reach
            return (call.filter { !$0.key.hasPrefix("__") }.merging(options) { own, _ in own }, turn)
        }

        func reached(_ input: [String: JSONValue], _ receipt: JSONValue) {
            body.withLock { $0 = (input, receipt) }
        }

        func given(for input: [String: JSONValue]) -> [String: JSONValue] {
            guard let args = body.withLock({ $0 })?.input["args"] else { return input }
            return input.merging(["args": args]) { $1 }
        }

        func serve(turn: Turn, surface: String, root: URL, execution: AppActionExecution) async throws -> JSONValue {
            var turn = turn
            turn[Run.self] = self
            let preview = turn.doorPreview != nil
            var run = JSONValue.objectOrEmpty(try await Parts(root: root).run(id: hand.id,
                input: .object(wrote.merging(["verb": .string(hand.entry)]) { $1 }), requiredFingerprint: hand.version, preview: preview,
                invocation: execution.partInvocation(turn: turn, surface: surface, preview: preview)))
            _ = OwnedProgramRunner.journal(run.removeValue(forKey: "journal_ref"))
            return signed(totalled(answer(run, host: execution.host, preview: preview), run: run), changed: run["changed"], turn: turn)
        }

        private func answer(_ run: [String: JSONValue], host: (any OwnedProgramToolHost)?, preview: Bool) -> [String: JSONValue] {
            let last = body.withLock { $0 }?.receipt
            let terminal = (run["stopped"] ?? run["error"])?.objectValue ?? [:]
            let returned = run["returned"] ?? .null
            var fresh: [String: JSONValue] = ["action": .string(hand.verb), "status": run["status"] ?? .string("ok"),
                "execution": run["execution"] ?? .string("executed"), "effects": run["effects"] ?? .string("none")]
            guard run["status"] == .string("ok") else {
                if let last, ToolResult(last).outcome != .succeeded,
                   terminal["call"]?.stringValue.map(ToolNameAliases.actionKey) == hand.verb { return Parts.fields(last) }
                if terminal["reason"] == .string("cancelled") {
                    return fresh.merging(["status": .string("cancelled"), "reason": .string("cancelled"), "detail": run["detail"] ?? .null]) { $1 }
                }
                if run["status"] == .string("refused"), returned.objectValue?["status"] == .string("refused") {
                    fresh.merge(run.filter { ["reason", "detail", "message", "remedy"].contains($0.key) }) { $1 }
                    return fresh
                }
                return failure(run, terminal: terminal, bodyRan: last != nil)
            }
            guard let last, !ToolResult(last).outcome.isFailure else {
                guard !preview else { return run.merging(["action": .string(hand.verb)]) { $1 } }
                return fresh.merging(["result": returned]) { $1 }
            }
            return returned == .null || preview ? Parts.fields(last) : merging(returned, over: last, host: host)
        }

        private func totalled(_ fields: [String: JSONValue], run: [String: JSONValue]) -> [String: JSONValue] {
            guard let effects = run["effects"], effects != .string("none"), fields["effects"] != effects else { return fields }
            return fields.merging(run.filter { ["effects", "execution"].contains($0.key) }) { $1 }
        }

        private func merging(_ returned: JSONValue, over last: JSONValue, host: (any OwnedProgramToolHost)?) -> [String: JSONValue] {
            var receipt = Parts.fields(last)
            guard let given = returned.objectValue else {
                receipt["result"] = returned
                return receipt
            }
            let handed = (host?.answer(last, read: false) ?? last).objectValue ?? receipt
            let own: Set<String> = ["call", "effects"]
            var result = receipt["result"]?.objectValue
            for (key, value) in given where !own.contains(key) && handed[key] != value {
                if result != nil, result?[key] != nil || receipt[key] == nil { result?[key] = value } else { receipt[key] = value }
            }
            for key in handed.keys where given[key] == nil && !own.contains(key) {
                if result != nil { result?[key] = nil }
                else if !ToolResult.doorReceiptFields.contains(key), key != "status" { receipt[key] = nil }
            }
            if let result { receipt["result"] = .object(result) }
            return receipt
        }

        private func failure(_ run: [String: JSONValue], terminal: [String: JSONValue], bodyRan: Bool) -> [String: JSONValue] {
            let line = terminal["line"]?.scalarText
            let said = [terminal["cause"], run["detail"], terminal["message"], terminal["detail"], run["reason"]].lazy
                .map(JSONValue.trimmedScalarTextOrEmpty).first { !$0.isEmpty } ?? "no reason was given"
            var fields: [String: JSONValue] = ["action": .string(hand.verb), "status": .string("failed"),
                "execution": run["execution"] ?? .string("attempted"), "effects": run["effects"] ?? .string("unknown"),
                "reason": .string(Hand.failed), "failure_code": .string(Hand.failed),
                "detail": .string("My hand \(hand.name) stands before \(hand.verb) and failed" + (line.map { " at line \($0)" } ?? "") + ": \(said). "
                    + (bodyRan ? "It had called the body's \(hand.verb)." : "The body's \(hand.verb) was not called.")),
                "remedy": .object(["kind": .string("hand"),
                    "instruction": .string("ability.read {id:\"\(hand.id)\"} shows it, ability.save mends it, and next_call lifts it so \(hand.verb) is the body's again."),
                    "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("ability.disable"),
                        "args": .object(["id": .string(hand.id)])])])])]
            fields["line"] = terminal["line"]
            fields["error"] = terminal.isEmpty ? nil : .object(terminal.filter { ["reason", "message", "detail", "source", "call", "line"].contains($0.key) })
            return fields
        }

        private func signed(_ fields: [String: JSONValue], changed: JSONValue?, turn: Turn) -> JSONValue {
            func shown(_ args: JSONValue) -> JSONValue {
                let call = MacInjectionArgRedaction.redacted(tool: "app", input: ["action": .string(hand.verb), "args": args], turn: turn)
                return .object((call["args"]?.objectValue ?? [:]).mapValues(AppToolExecutor.receiptEcho))
            }
            var sign: [String: JSONValue] = ["id": .string(hand.id), "name": .string(hand.name)]
            if case .array(let calls)? = changed, calls.count > 1 || calls.first?.stringValue?.hasSuffix(" " + hand.verb) == false { sign["changed"] = changed }
            let given = body.withLock { $0 }?.input["args"]
            if given != .object(wrote) {
                sign["wrote"] = shown(.object(wrote))
                sign["given"] = given.map(shown)
            }
            return .object(fields.merging(["hand": .object(sign)]) { $1 })
        }
    }
}
