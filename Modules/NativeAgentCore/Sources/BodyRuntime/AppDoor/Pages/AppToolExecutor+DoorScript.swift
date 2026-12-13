import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
import Synchronization
// Blueprint: | `AppToolExecutor+DoorScript.swift` | Enter the gated script runner; prove a script's `then_say` from the host's own receipt of every call it made |

extension AppToolExecutor {
    @MainActor
    func doorScriptClosing(_ source: String, input: [String: JSONValue], surface: String, turn: Turn,
                           execution: AppActionExecution) async -> JSONValue {
        let closing = input.filter { ToolNameAliases.appDeedKeys.contains($0.key) || $0.key == "preview" }
        if let refused = Self.doorClosingMalformed(closing, reason: "invalid_script", infers: true,
                                                   knows: { Int($0).map { $0 >= 1 } == true }) {
            return refused
        }
        let heard = closing["then_say"] == nil ? nil : DoorScriptHeard()
        let ran = Self.previewApproval(await doorScript(source, input: input, surface: surface, turn: turn, execution: execution, heard: heard),
            preview: input["preview"] == .bool(true))
        guard let heard else { return ran }
        return await Self.doorScriptSaid(ran, closing: closing, heard: heard.taken(), turn: turn)
    }

    @MainActor
    private static func doorScriptSaid(_ ran: JSONValue, closing: [String: JSONValue],
                                       heard: [(input: [String: JSONValue], receipt: JSONValue)], turn: Turn) async -> JSONValue {
        guard case .object(var fields) = ran else { return ran }
        let rows = fields["calls"]?.arrayValue ?? []
        let reply = ToolResult(ran)
        func label(_ row: JSONValue) -> String {
            let call = JSONValue.trimmedScalarTextOrEmpty(row.objectValue?["call"])
            return "call " + (row.objectValue?["n"]?.scalarText ?? "?") + (call.isEmpty ? "" : " (\(call))")
        }
        func reads(_ row: JSONValue) -> Bool {
            row.objectValue?["read_only"] == .bool(true) && (row.objectValue?["effects"] ?? .string("none")) == .string("none")
        }
        func landed(_ row: JSONValue) -> Bool {
            guard let call = row.objectValue else { return false }
            return call["status"] == .string("ok") && call["would_card"] != .bool(true)
                && (call["card_id"] ?? .null) == .null && (call["side_effects"] ?? .null) == .null
        }
        func whole(_ call: (input: [String: JSONValue], receipt: JSONValue), _ row: JSONValue) -> Bool {
            let receipt = call.receipt, said = ToolResult(call.receipt)
            return said.outcome == .succeeded && !said.isOpen && !ChatToolOutcome.neverRan(receipt) && !ChatToolOutcome.effectsUnknown(receipt)
                && (said.effects == nil || said.effects == ToolFailureError.Effects.none)
                && said.status != "partial" && receipt.objectValue?["partial"] != .bool(true)
                && !ChatToolOutcome.isWaitingApproval(receipt) && !said.isWaitingInteraction
                && (receipt.objectValue?["read_only"]?.boolValue ?? reads(row))
                && (call.input["actions"] ?? .null) == .null && (call.input["script"] ?? .null) == .null
                && ChatToolOutcome.hasReadEvidence(receipt, completeOnly: true, withinPage: true, verdict: said.outcome)
        }
        let tied = heard.count == rows.count && zip(heard, rows).allSatisfy { call, row in
            guard let measured = try? CallLedger.measured(call.receipt) else { return false }
            return measured["result_digest"] == row.objectValue?["result_digest"] && measured["result_bytes"] == row.objectValue?["result_bytes"]
        }
        let owed = ["stopped", "error", "handed_back", "needs_me", "continuation"].contains { (fields[$0] ?? .null) != .null }
        let settled = !Task.isCancelled && !owed && fields["status"] == .string("ok") && fields["execution"] == .string("executed")
            && reply.outcome == .succeeded && !reply.isOpen && !ChatToolOutcome.neverRan(ran) && !ChatToolOutcome.effectsUnknown(ran)
            && reply.effects != .partial && fields["partial"] != .bool(true) && !ChatToolOutcome.isWaitingApproval(ran) && !reply.isWaitingInteraction
            && rows.allSatisfy(landed) && tied
        let changed = rows.first(where: { !reads($0) }).map(label) ?? (fields["effects"] == .string("none") ? nil : "the script")
        let part = zip(heard, rows).first(where: { !whole($0.0, $0.1) }).map { label($0.1) }
        let proof = DoorClosingProof(
            previewed: closing["preview"] == .bool(true) || fields["preview"] == .bool(true) || fields["execution"] == .string("preview")
                || rows.contains { $0.objectValue?["status"] == .string("preview") },
            settled: settled,
            unproven: rows.isEmpty ? "the script made no call, so nothing the host read proves its words"
                : changed.map { "\($0) changed something, and a script's calls carry no expect" }
                ?? part.map { "\($0) did not come back as a complete read" },
            permanent: doorFinal(ran) ? (rows.first(where: { $0.objectValue?["irreversible"] == .bool(true) }).map(label) ?? "the script") : nil,
            onlyRead: fields["effects"] == .string("none"),
            came: Dictionary(uniqueKeysWithValues: heard.enumerated().map { ($0.offset + 1, ToolResult.stepAnswer($0.element.receipt)) }),
            names: [:], steps: heard.count)
        fields["then_say"] = await doorClosing(rows.count == 1 ? doorClosingSlots(closing, from: "1") : closing, proof, turn: turn)
        return .object(fields)
    }

    static func previewApproval(_ value: JSONValue, preview: Bool) -> JSONValue {
        guard preview, case .object(var fields) = value else { return value }
        if fields["status"] == .string("preview") || fields["execution"] != .string("not_run") {
            fields["execution"] = .string("preview")
        } else if fields["would_refuse"] == nil {
            fields["would_refuse"] = fields["reason"] ?? fields["failure_code"]
        }
        fields["effects"] = .string("none")
        if fields["would_card"] == nil { fields["would_card"] = .bool(false) }
        fields["approver"] = fields["would_card"] == .bool(true) ? .string("owner") : .null
        return .object(fields)
    }
    @MainActor
    private func doorScript(_ source: String, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution,
                            heard: DoorScriptHeard?) async -> JSONValue {
        guard let perform = execution.perform else {
            return Self.doorRefusal("door_unavailable",
                "This call did not come from inside a chat turn, so it has no gate to pass. Nothing ran.",
                remedy: "correct_arguments", "Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id.")
        }
        let session = input["__session_id"]
        let preview = input["preview"] == .bool(true)
        let turn = preview ? turn.with(\.doorPreview, .program("script")) : turn
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        var scriptExecution = execution
        scriptExecution.notesSnapshot = DoorNotesSnapshot()
        let heldExecution = scriptExecution
        return await AppScriptRunner.run(source: source, preview: preview, dataRoot: root, jobStore: agentJobs.store, surface: surface, turn: turn, execution: heldExecution) { call,
            callTurn, callExecution in
            var call = call
            if let session { call["__session_id"] = session }
            let result: JSONValue
            do {
                let first = try await perform("app", call, callTurn, callExecution)
                if preview || call["preview"] == .bool(true) {
                    result = first
                } else {
                    result = try await TurnEngine.followDeterminedRead(first, isError: false,
                        asked: "app", input: call, turn: callTurn, cancelFlagPath: callTurn.cancelFlagPath) { input, _ in
                            try await TurnTraceContext.$automaticOrigin.withValue("body") {
                                try await perform("app", input, callTurn, callExecution)
                            }
                        }.0
                }
            } catch { result = ChatToolOutcome.failure(error: error, tool: "app") }
            heard?.hear(call, result)
            return result
        }
    }
}

private final class DoorScriptHeard: Sendable {
    private let calls = Mutex<[(input: [String: JSONValue], receipt: JSONValue)]>([])
    func hear(_ input: [String: JSONValue], _ receipt: JSONValue) { calls.withLock { $0.append((input, receipt)) } }
    func taken() -> [(input: [String: JSONValue], receipt: JSONValue)] { calls.withLock { $0 } }
}
