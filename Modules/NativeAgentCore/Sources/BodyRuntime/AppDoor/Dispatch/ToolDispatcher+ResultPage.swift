import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+ResultPage.swift` | Read retained results, distinguish script-only observations and flush pending receipts before offering an exact trace lookup |

extension ToolDispatcher {
    func impl_tool_result_page(turn: Turn, input: ToolResultPageArgs) async -> JSONValue {
        let pages = input.pages.map { $0.wire.exactIntegerValue ?? 0 } ?? (input.raw == true ? 1 : ProviderToolResultRecoveryStore.usualSectionPages)
        guard pages >= 1 else {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "reason": .string("invalid_pages"),
                "recovery_hint": .string("""
                    Set pages to a whole number from 1, or omit it for the usual read. Keep result_handle, query and raw unchanged; do not rerun the \
                    original operation.
                    """),
            ])
        }
        let held: (ScriptObservations.Lookup, ScriptObservations.Observation)?
        if ScriptObservations.names(input.resultHandle) {
            let name = input.resultHandle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let lookup = turn[ScriptObservations.Lookup.self] else {
                return .object(["status": .string("refused"), "effects": .string("none"), "reason": .string("observation_unavailable"),
                    "detail": .string("Observation handles work only inside a live top-level app script in the original turn. Use app.result.page({result_handle: handle}).")])
            }
            guard let observation = lookup.read(name, turn: turn) else {
                return ScriptObservations.Lookup.unavailable
            }
            held = (lookup, observation)
        } else { held = nil }
        if let select = input.select {
            let paths = select.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let handle = input.resultHandle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !handle.isEmpty, (1...12).contains(paths.count) else {
                return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string("invalid_select"),
                    "recovery_hint": .string("Give result_handle and select as 1 to 12 comma-separated paths, such as \"rows.id, rows.title, total\".")])
            }
            if let (lookup, observation) = held {
                return lookup.receipt(observation, await ProviderToolResultRecoveryStore.shared.observation(observation, turn: turn, paths: paths))
            }
            return await prepareReceiptLookup(turnId: turn.id, await ProviderToolResultRecoveryStore.shared.selected(
                handle: handle, paths: paths, dataRoot: dataRoot, turn: turn))
        }
        let handle = input.resultHandle
        guard !handle.isEmpty else {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "reason": .string("missing_result_handle"),
                "recovery_hint": .string("Copy result_handle from a retained bounded_tool_result response."),
            ])
        }
        let page = input.page.map { $0.wire.exactIntegerValue ?? -1 } ?? 0
        guard page >= 0 else {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "reason": .string("invalid_page"),
                "recovery_hint": .string("""
                    Set page to a whole number starting at 0, or copy next_page from the previous response. Keep result_handle, query and raw \
                    unchanged; do not rerun the original operation.
                    """),
            ])
        }
        let query = input.raw == true ? nil : (input.query ?? "")
        if let (lookup, observation) = held {
            if input.page == nil, input.pages == nil, input.query == nil, input.raw == nil {
                return lookup.receipt(observation, .object(["status": .string("completed"), "value": observation.value,
                    "source_call": observation.source]))
            }
            return lookup.receipt(observation, await ProviderToolResultRecoveryStore.shared.observation(observation, turn: turn,
                page: page, query: query, pages: pages))
        }
        return await prepareReceiptLookup(turnId: turn.id, await ProviderToolResultRecoveryStore.shared.page(
            handle: handle,
            page: page,
            dataRoot: dataRoot,
            turn: turn,
            query: query,
            pages: pages
        ))
    }

    private func prepareReceiptLookup(turnId: String, _ answer: JSONValue) async -> JSONValue {
        guard let next = answer.objectValue?["remedy"]?.objectValue?["next_call"]?.objectValue?["input"]?.objectValue,
              next["args"]?.objectValue?["receipt_id"]?.stringValue != nil else { return answer }
        try? await TurnTraceBus.shared.flush(turnId: turnId)
        return answer
    }
}
