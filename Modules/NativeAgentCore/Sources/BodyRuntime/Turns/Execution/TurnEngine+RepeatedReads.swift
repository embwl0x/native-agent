import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+RepeatedReads.swift` | Compare complete model readings still in the request, leaving the dispatch and script answers intact |

extension TurnEngine {
    nonisolated static func wholeRead(_ call: ToolDispatchRecord, shown: JSONValue?) -> Bool {
        let result = window(call.result)
        guard let fields = result.objectValue, let shown,
              !ChatToolDispatchTracer.isPreview(tool: call.name, input: call.input),
              fields["provider_projection"] == nil, fields["full_result_in_transcript"] != .bool(false),
              fields["repeat_note"] == nil, fields["next_result"] == nil, fields["resolved"] == nil, !cut(result) else { return false }
        if call.input["script"] != nil, ScriptObservations.reused(in: call.result) { return false }
        for receipt in [result] + (fields["receipts"]?.arrayValue ?? []) {
            let acts = ActDid.inOrder(receipt)
            guard let row = receipt.objectValue, !acts.isEmpty, acts.allSatisfy({ $0 == .looked }),
                  ModelReceipt.settled(row) else { return false }
            let value = ToolResult.stepAnswer(receipt)
            guard ScriptObservations.coverage(receipt, value: value) != "clipped",
                  value.objectValue?["gaps"]?.arrayValue?.isEmpty != false else { return false }
        }
        if call.input["action"] == .string("mac.look")
            || call.input["actions"]?.arrayValue?.contains(where: { $0.objectValue?["action"] == .string("mac.look") }) == true {
            return shown == localTimes(modelReceipt(call.result, name: call.name, input: call.input))
        }
        return true
    }

    nonisolated private static func window(_ value: JSONValue) -> JSONValue {
        guard var fields = value.objectValue else { return value }
        if fields["version"]?.nonblankString != nil, fields["has_more"] == .bool(true), fields["next"]?.objectValue != nil {
            fields["truncated"] = nil
        }
        fields["result"] = fields["result"].map(window)
        fields["receipts"] = fields["receipts"].map { rows in rows.arrayValue.map { .array($0.map(window)) } ?? rows }
        return .object(fields)
    }

    nonisolated private static func cut(_ value: JSONValue) -> Bool {
        if let rows = value.arrayValue { return rows.contains(where: cut) }
        guard let fields = value.objectValue else { return false }
        return ToolResult.cutShort(fields) || fields["partial"] == .bool(true) || SenseScreenThings.goesOn(fields)
            || fields.values.contains(where: cut)
    }

    nonisolated static func repeatedReceipt(_ content: String, call: ToolDispatchRecord, prior: [ToolDispatchRecord], turn: Turn, chrome: ChromeLooks?) -> String? {
        let answer: JSONValue
        if let chrome {
            guard let changes = chrome.compared(prior: prior) else { return nil }
            answer = changes
        } else {
            guard let changes = sameCall(content, call: call, prior: prior) else { return nil }
            answer = changes
        }
        guard let short = try? answer.receiptText(), short.utf8.count < content.utf8.count else { return nil }
        TurnTraceBus.fireFromContext(kind: "tool.receipt.repeat", payload: .object([
            "tool": .string(ChatSecretRedactor.redactText(call.name)), "repeat": .int(1)]), turn: turn)
        return short
    }

    nonisolated private static func sameCall(_ content: String, call: ToolDispatchRecord, prior: [ToolDispatchRecord]) -> JSONValue? {
        let asked = ParallelToolDispatch.asked(call.input)
        guard let previous = prior.last(where: { $0.name == call.name && ParallelToolDispatch.asked($0.input) == asked }),
              previous.lookHeld, let held = previous.wholeLook,
              let before = try? JSONValue.parse(Data(held.utf8)), let now = try? JSONValue.parse(Data(content.utf8)),
              let fields = now.objectValue, let old = before.objectValue else { return nil }
        var answer: [String: JSONValue]
        if let steps = call.input["actions"]?.arrayValue {
            guard let rows = fields["receipts"]?.arrayValue, let priorRows = old["receipts"]?.arrayValue,
                  rows.count == priorRows.count, rows.count == steps.count,
                  fields.filter({ $0.key != "receipts" }) == old.filter({ $0.key != "receipts" }) else { return nil }
            var changes: [JSONValue] = []
            for (row, priorRow) in zip(rows, priorRows) {
                guard let sent = row.objectValue, let was = priorRow.objectValue,
                      let step = sent["step"], step == was["step"], sent["action"] == was["action"],
                      let input = ReceiptSteps.request(step, in: steps),
                      var change = readChange(sent, since: was, input: input, tool: call.name, door: true) else { return nil }
                change["step"] = step
                changes.append(.object(change))
            }
            answer = fields
            answer["receipts"] = .array(changes)
        } else {
            if call.input["script"] != nil, before != now { return nil }
            guard let change = readChange(fields, since: old, input: call.input, tool: call.name,
                                          door: call.result.objectValue?["action"] != nil) else { return nil }
            answer = change
        }
        answer["since"] = .string("This same call earlier this turn.")
        return .object(answer)
    }

    nonisolated private static func readChange(_ fields: [String: JSONValue], since old: [String: JSONValue],
        input: [String: JSONValue], tool: String, door: Bool) -> [String: JSONValue]? {
        let action = input["action"]?.stringValue.map(ToolNameAliases.actionKey) ?? ToolNameAliases.appAction(tool)
        guard action != "mac.look", action != "chrome.look", action != "chrome.snapshot" else { return nil }
        let wrapped = door && fields["result"]?.objectValue != nil
        let current = wrapped ? fields["result"] ?? .null : .object(fields)
        let earlier = wrapped ? old["result"] ?? .null : .object(old)
        guard WorkRows.window(current) == WorkRows.window(earlier),
              !wrapped || fields.filter({ $0.key != "result" }) == old.filter({ $0.key != "result" }) else { return nil }
        let body = current.objectValue ?? [:]
        let owner = action.flatMap { try? AppActions.action($0, in: AppActions.seedActions) }
        let rolling = WorkRows.rollingLists(in: current, for: input)
        var looked = owner?.looked ?? []
        if !rolling.isEmpty { looked.insert("since") }
        let partial = [current, earlier].contains { ScriptObservations.coverage($0, value: $0) != "complete" }
        let news = WorkRows.news(in: current, since: earlier, primary: nil, looked: looked, matching: true, partial: partial,
                                 pages: partial ? nil : rolling, action: action)
        var answer = [String: JSONValue]()
        answer["changes"] = .string(news ?? "Nothing changed.")
        for key in [WhoseWords.key, WhoseWords.sightKey, "untrusted_remote_data", "steered_by"] {
            answer[key] = fields[key] ?? body[key]
        }
        return answer
    }
}
