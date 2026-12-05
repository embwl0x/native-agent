import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftToolDispatcher+ResultPage.swift` | Exact result-read action and receipt recovery |

extension SwiftToolDispatcher {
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
        if let select = input.select {
            let paths = select.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let handle = input.resultHandle?.trimmingCharacters(in: .whitespacesAndNewlines), !handle.isEmpty, (1...12).contains(paths.count) else {
                return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string("invalid_select"),
                    "recovery_hint": .string("Give result_handle and select as 1 to 12 comma-separated paths, such as \"rows.id, rows.title, total\".")])
            }
            return await heldReceiptPointer(turnId: turn.id, await ProviderToolResultRecoveryStore.shared.selected(
                handle: handle, paths: paths, dataRoot: dataRoot, turn: turn))
        }
        if input.resume == true {
            let handle = input.resultHandle?.trimmingCharacters(in: .whitespacesAndNewlines)
            return await heldReceiptPointer(turnId: turn.id, await ProviderToolResultRecoveryStore.shared.continueReading(
                handle: handle?.isEmpty == false ? handle : nil,
                dataRoot: dataRoot, turn: turn, pages: pages,
                query: input.query, raw: input.raw == true))
        }
        guard let handle = input.resultHandle, !handle.isEmpty else {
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
        return await heldReceiptPointer(turnId: turn.id, await ProviderToolResultRecoveryStore.shared.page(
            handle: handle,
            page: page,
            dataRoot: dataRoot,
            turn: turn,
            query: input.raw == true ? nil : (input.query ?? ""),
            pages: pages,
            textPreviews: []
        ))
    }

    /// An unavailable output points at its dispatch receipt only while the trace still holds it. Every receipt is dated by its own time in the
    /// trace, which keeps details `ExperienceStore.detailHorizon`. A receipt the whole readable trace no longer holds within that gets no pointer,
    /// and the answer says the detail aged out; a trace that cannot be read whole leaves the pointer as it was.
    func heldReceiptPointer(turnId: String, _ answer: JSONValue) async -> JSONValue {
        guard case .object(var fields) = answer, case .object(let remedy)? = fields["remedy"],
              let id = remedy["next_call"]?.objectValue?["input"]?.objectValue?["args"]?.objectValue?["receipt_id"]?.stringValue else { return answer }
        // This turn's receipts still on their way to the trace land first, so a fresh receipt is never read as aged out.
        try? await TurnTraceBus.shared.flush(turnId: turnId)
        guard let trace = try? await TurnTraceRecentReader(dataRootOverride: dataRoot).read(history: true,
                  since: Date().addingTimeInterval(-ExperienceStore.detailHorizon), kinds: ["tool.dispatch"], includeFirstRetainedAt: false),
              trace.completeSequences,
              !trace.events.contains(where: { $0.payload.objectValue?["phase"] == .string("end")
                  && $0.payload.objectValue?["receipt"]?.objectValue?["id"] == .string(id) }) else { return answer }
        let days = Int(ExperienceStore.detailHorizon / 86_400)
        fields["detail"] = .string("""
            This retained output is unavailable, and its dispatch receipt is no longer in the trace: trace details are kept \(days) days, so \
            the detail aged out. Missing output does not establish failure; never repeat a write to recover output.
            """)
        fields["receipt_aged_out"] = .bool(true)
        fields["remedy"] = Repair.terminal(instruction: """
            This handle and its receipt can no longer be read back; retained result files are pruned with trace details. \
            Inspect the affected state itself before any further change; never repeat a write to recover output.
            """)
        return .object(fields)
    }
}
