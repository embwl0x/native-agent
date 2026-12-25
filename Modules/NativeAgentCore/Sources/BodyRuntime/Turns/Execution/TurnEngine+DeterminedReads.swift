import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MindCore
import MacNerves
// Blueprint: | `TurnEngine+DeterminedReads.swift` | Follow exact determined reads and record repeated receipts |

extension TurnEngine {
    nonisolated static func followingRead(_ prepared: PreparedToolCall, result: JSONValue, isError: Bool,
        priorDispatches: [TurnEngineResult.ToolDispatchRecord], tools: any ToolDispatchClient, surface: String,
        cancelFlagPath: URL?, turn: Turn, work: ChatTurnWork) async -> (JSONValue, Bool) {
        guard turn.doorPreview == nil, turn.partID == nil, turn.act == nil, work.invocation.appDoor == nil,
              prepared.dispatchInput["preview"] != .bool(true) else { return (result, isError) }
        let turn = turn.with(\.outerInvocationID, prepared.invocationID)
        let slot = UUID().uuidString
        turn[HeldSends.Carries.self]?.admit(slot)
        let followed = (try? await followDeterminedRead(result, isError: isError, asked: prepared.internalName, input: prepared.dispatchInput,
            turn: turn, priorDispatches: priorDispatches, cancelFlagPath: cancelFlagPath) { input, act in
            try await TurnTraceContext.$automaticOrigin.withValue("body") {
                try await AppDoorReentry.call("app", input: input, surface: surface,
                    turn: turn.with(\.act, act ?? turn.act).with(\.invocationID, slot), invocation: work.invocation, tools: tools)
            }
        }) ?? (result, isError)
        turn[HeldSends.Carries.self]?.finish(slot, result: followed.0)
        return followed
    }

    nonisolated(nonsending) package static func followDeterminedRead(_ result: JSONValue, isError: Bool, asked tool: String, input asked: [String: JSONValue], turn: Turn,
        priorDispatches: [TurnEngineResult.ToolDispatchRecord] = [], cancelFlagPath: URL? = nil,
        run: ([String: JSONValue], String?) async throws -> JSONValue) async throws -> (JSONValue, Bool) {
        let stopFlag = cancelFlagPath ?? turn.cancelFlagPath
        var seen = Set<String>()
        func nextInput(_ result: JSONValue) -> [String: JSONValue]? {
            guard case .object(let fields) = result, fields["has_more"] != .bool(true),
                  let next = fields["remedy"]?.objectValue?["next_call"]?.objectValue,
                  next["tool"] == .string("app"), let input = next["input"]?.objectValue, input["preview"] != .bool(true) else { return nil }
            return input
        }
        nonisolated(nonsending) func follow(_ result: JSONValue, isError: Bool, original: Bool, called: JSONValue) async throws -> (JSONValue, Bool) {
            let candidate = nextInput(result)
            let askedRead: Bool
            if original, candidate != nil {
                if tool == "app", let exact = try? JSONValue.object(asked).serialize(pretty: false) { seen.insert(exact) }
                askedRead = tool == "app"
                    ? (try? await AppToolExecutor.doorStoreRead { try AppToolExecutor.doorReadOnly(asked, turn: turn) }) != nil
                    : (try? PermissionLaw.toolClass(tool, input: asked, turn: turn)) == .read
            } else { askedRead = true }
            guard !dispatchCancelSignalled(stopFlag), let input = candidate, case .object(var fields) = result,
                  (try? await AppToolExecutor.doorStoreRead { try AppToolExecutor.doorReadOnly(input, turn: turn) }) != nil,
                  let exact = try? JSONValue.object(input).serialize(pretty: false), seen.insert(exact).inserted else { return (result, isError) }
            let read: JSONValue
            let records = priorDispatches + (turn.execution?.toolRecords ?? [])
            let requested = input.filter { !$0.key.hasPrefix("__") }
            if let at = records.lastIndex(where: {
                $0.name == "app" && $0.input.filter { !$0.key.hasPrefix("__") } == requested
            }), ToolResult(records[at].result).outcome == .succeeded, ToolResult(result).effects == ToolFailureError.Effects.none,
               records[(at + 1)...].allSatisfy({ ToolResult($0.result).effects == ToolFailureError.Effects.none }) {
                let earlier = records[at]
                var pointer = earlier.result.objectValue?.filter { ["status", "state", "reason", "effects", ActDid.key, ActCame.key, "dispatch_receipt_id", "dispatch_receipt_source"]
                    .contains($0.key) } ?? [:]
                pointer["status"] = .string(ChatToolOutcome.ExactResultClass.succeeded.receipt.status)
                pointer["repeat"] = .int(1)
                pointer["repeat_note"] = .string("This read already ran in this turn; use its earlier result "
                    + (pointer["dispatch_receipt_id"]?.stringValue ?? earlier.id ?? "for the same app input") + ".")
                read = .object(pointer)
            } else {
                do { read = try await run(input, fields["dispatch_receipt_id"]?.stringValue) }
                catch let error as CancellationError { throw error }
                catch { read = ChatToolOutcome.failure(error: error, tool: "app") }
                turn.execution?.keepTools([.init(name: "app", input: input, ranCall: ("app", input), result: read)])
            }
            let followed = try await follow(read,
                isError: !ChatToolOutcome.outputLooksSuccessful(read) && !ChatToolOutcome.isWaitingOnPerson(read), original: false, called: .object(input))
            guard askedRead || fields["reason"] == .string("action_route"), fields["status"] == .string("refused"),
                  fields["effects"] == .string("none") else {
                var remedy = fields["remedy"]?.objectValue ?? [:]
                remedy["next_call"] = .null
                remedy["instruction"] = .string("next_result is the read this asked for, already made"
                    + (remedy["instruction"]?.stringValue.map { ": " + $0 } ?? "."))
                fields["remedy"] = .object(remedy)
                if fields["try_instead"] == .object(input) { fields["try_instead"] = nil }
                if fields["next_call"] != nil { fields["next_call"] = .null }
                fields["next_result"] = followed.0
                return (.object(fields), isError)
            }
            var resolved = followed.0.objectValue ?? ["content": followed.0]
            resolved["argument_notes"] = .array([.object(["reason": fields["reason"] ?? .null, "called": called, "ran_as": .object(input)])]
                + (resolved["argument_notes"]?.arrayValue ?? []))
            resolved["resolved"] = input["action"] ?? .object(input)
            return (.object(resolved), followed.1)
        }
        return try await follow(result, isError: isError, original: true,
            called: tool == "app" ? .object(asked) : .object(["tool": .string(tool), "input": .object(asked)]))
    }

    nonisolated static func repeatedReceipt(_ result: JSONValue, name: String, input: [String: JSONValue],
        priorDispatches: [TurnEngineResult.ToolDispatchRecord], appDoor: Bool) -> JSONValue {
        let script = name == "app" && input["script"]?.stringValue != nil
        if script, ScriptObservations.reused(in: result) { return result }
        guard ActDid.inOrder(result).allSatisfy({ $0 == .looked }) else { return result }
        let answer = receiptAnswer(result, script: script)
        let repeats = priorDispatches.reversed().lazy.filter { $0.name == name && $0.input == input }.prefix {
            receiptAnswer(appDoor ? ToolNameAliases.appCallPointers($0.result) : $0.result, script: script) == answer
        }.count
        guard repeats > 0 else { return result }
        var fields = result.objectValue ?? ["result": result, "repeat_wrapped_value": .bool(true),
            "status": .string(ToolResult(result).outcome.receipt.status)]
        fields["repeat"] = .int(Int64(repeats))
        fields["repeat_note"] = .string("Same answer as the last \(repeats == 1 ? "time" : "\(repeats) times") you made this call this turn.")
        return .object(fields)
    }

    nonisolated static func traceRepeatedReceipt(_ receipt: JSONValue, original: JSONValue, tool: String, turn: Turn) {
        guard let count = receipt.objectValue?["repeat"], receipt != original else { return }
        TurnTraceBus.fireFromContext(kind: "tool.receipt.repeat", payload: .object([
            "tool": .string(ChatSecretRedactor.redactText(tool)), "repeat": count]), turn: turn)
    }

    nonisolated private static func receiptAnswer(_ result: JSONValue, script: Bool) -> JSONValue {
        guard case .object(var fields) = result else { return result }
        if script { fields["observations"] = nil }
        fields[Hand.offered] = nil
        if fields["dispatch_receipt_source"] == .string("detail") {
            fields["dispatch_receipt_id"] = nil
            fields["dispatch_receipt_source"] = nil
        }
        if fields["ability_run"]?.objectValue != nil { fields["ability_run"] = nil }
        if fields["action"] != nil, case .object(var returned)? = fields["result"], returned["ability_run"]?.objectValue != nil {
            returned["ability_run"] = nil
            if returned["dispatch_receipt_source"] == .string("detail") {
                returned["dispatch_receipt_id"] = nil; returned["dispatch_receipt_source"] = nil
            }
            fields["result"] = .object(returned)
        }
        return .object(fields)
    }
}
