import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MindCore
import MacNerves
// Blueprint: | `SwiftNativeTurnEngine+DeterminedReads.swift` | Follow exact determined reads and record repeated receipts |

extension SwiftNativeTurnEngine {
    /// A refused call whose corrected call the door has determined to be a read runs that read here, once, for every outcome
    /// the iteration publishes: dispatched slots before their row is written, undispatched ones before their result block.
    nonisolated static func followingRead(_ prepared: PreparedToolCall, result: JSONValue, isError: Bool,
        priorDispatches: [TurnEngineResult.ToolDispatchRecord], tools: any ToolDispatchClient, surface: String,
        cancelFlagPath: URL?, turn: Turn, work: ChatTurnWork) async -> (JSONValue, Bool) {
        guard turn.doorPreview == nil, turn.partID == nil, turn.act == nil, work.invocation.appDoor == nil,
              prepared.dispatchInput["preview"] != .bool(true) else { return (result, isError) }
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
        if tool == "app", let exact = try? JSONValue.object(asked).serialize(pretty: false) { seen.insert(exact) }
        nonisolated(nonsending) func follow(_ result: JSONValue, isError: Bool, askedRead: Bool, called: JSONValue) async throws -> (JSONValue, Bool) {
            guard !dispatchCancelSignalled(stopFlag), case .object(var fields) = result,
                  fields["has_more"] != .bool(true),
                  let next = fields["remedy"]?.objectValue?["next_call"]?.objectValue,
                  next["tool"] == .string("app"), let input = next["input"]?.objectValue, input["preview"] != .bool(true),
                  (try? AppToolExecutor.doorReadOnly(input, turn: turn)) == true,
                  let exact = try? JSONValue.object(input).serialize(pretty: false), seen.insert(exact).inserted else { return (result, isError) }
            let read: JSONValue
            if let earlier = (priorDispatches + (turn.execution?.toolRecords ?? [])).last(where: {
                $0.name == "app" && $0.input.filter { !$0.key.hasPrefix("__") } == input.filter { !$0.key.hasPrefix("__") }
            }) {
                var pointer = earlier.result.objectValue?.filter { ["status", "state", "reason", "effects", "dispatch_receipt_id", "dispatch_receipt_source"].contains($0.key) } ?? [:]
                pointer["status"] = .string(ToolResult(earlier.result).outcome == .unknown
                    ? pointer["status"]?.stringValue ?? "outcome_unknown" : ToolResult(earlier.result).outcome.receipt.status)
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
                isError: !ChatToolOutcome.outputLooksSuccessful(read) && !ChatToolOutcome.isWaitingOnPerson(read), askedRead: true, called: .object(input))
            guard askedRead || fields["reason"] == .string("action_route"), fields["status"] == .string("refused"),
                  fields["effects"] == .string("none") else {
                var remedy = fields["remedy"]?.objectValue ?? [:]
                remedy["next_call"] = .null
                remedy["instruction"] = .string([remedy["instruction"]?.stringValue, "The body already made that call; its result is next_result."]
                    .compactMap { $0 }.joined(separator: " "))
                fields["remedy"] = .object(remedy)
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
        return try await follow(result, isError: isError, askedRead: tool == "app" ? (try? AppToolExecutor.doorReadOnly(asked, turn: turn)) == true
            : (try? PermissionLaw.toolClass(tool, input: asked, turn: turn)) == .read,
            called: tool == "app" ? .object(asked) : .object(["tool": .string(tool), "input": .object(asked)]))
    }

    /// Resident and standing-bot returns read their turn's existing results through this one annotation owner.
    nonisolated static func repeatedReceipt(_ result: JSONValue, name: String, input: [String: JSONValue],
        priorDispatches: [TurnEngineResult.ToolDispatchRecord], appDoor: Bool) -> JSONValue {
        let answer = receiptAnswer(result)
        let repeats = priorDispatches.filter {
            $0.name == name && $0.input == input
                && receiptAnswer(appDoor ? ToolNameAliases.appCallPointers($0.result) : $0.result) == answer
        }.count
        guard repeats > 0 else { return result }
        var fields = result.objectValue ?? ["result": result, "repeat_wrapped_value": .bool(true),
            "status": .string(ToolResult(result).outcome.receipt.status)]
        fields["repeat"] = .int(Int64(repeats))
        fields["repeat_note"] = .string("Same call, same answer as your last \(repeats); nothing has changed.")
        return .object(fields)
    }

    nonisolated static func traceRepeatedReceipt(_ receipt: JSONValue, original: JSONValue, tool: String, turn: Turn) {
        guard let count = receipt.objectValue?["repeat"], receipt != original else { return }
        TurnTraceBus.fireFromContext(kind: "tool.receipt.repeat", payload: .object([
            "tool": .string(ChatSecretRedactor.redactText(tool)), "repeat": count]), turn: turn)
    }

    nonisolated private static func receiptAnswer(_ result: JSONValue) -> JSONValue {
        guard case .object(var fields) = result else { return result }
        if fields["repeat_wrapped_value"] == .bool(true), let value = fields["result"] { return receiptAnswer(value) }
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
        if case .int(let count)? = fields["repeat"],
           fields["repeat_note"] == .string("Same call, same answer as your last \(count); nothing has changed.") {
            fields["repeat"] = nil
            fields["repeat_note"] = nil
        }
        return .object(fields)
    }
}
