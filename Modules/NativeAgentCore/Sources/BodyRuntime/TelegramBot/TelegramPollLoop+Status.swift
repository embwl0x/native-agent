import Foundation
import NativeAgentShared
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramPollLoop+Status.swift` | Telegram command status and bounded turn previews. |

extension TelegramPollLoop {
    func buildStatusReply(destination: TelegramDestination) async -> String {
        let turn = await turnCoordinator.snapshot(destination: destination)
        let phase = await turnCoordinator.activeCard(destination: destination)?.snapshot().state.phase
        let model: String?
        var modelIssue: String?
        do { model = try await bot.telegramPlainModelPhrase() }
        catch { model = nil; modelIssue = error.localizedDescription }
        let approvals = await bot.approvalStatus(destination: destination)
        let input: JSONValue = .object([
            "kind": .string("status"), "waitingOnUser": .bool(phase == .blocked),
            "running": .bool(turn.isRunning),
            "hasPreview": .bool(turn.promptPreview?.isEmpty == false),
            "preview": turn.promptPreview.map { .string(Self.statusPreview($0)) } ?? .null,
            "model": .object(["status": .string(model == nil ? "unavailable" : "available"),
                "phrase": model.map(JSONValue.string) ?? .null]),
            "approvals": approvals
        ])
        let face = await TelegramProgressFace(dataRoot: dataRoot, call: partFace)
        let text = await face.text(input: input, row: "status")
        await face.close()
        return text + (modelIssue.map { " Next-turn model is unavailable: \($0)" } ?? "")
            + (approvals.objectValue?["status"] == .string("unavailable")
            ? " Approval status is unavailable; check the pending buttons or Desk in the Mac app." : "")
    }

    static func statusPreview(_ raw: String) -> String {
        let flattened = TurnTraceRedactor.redactText(raw)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if flattened.count <= 60 { return flattened }
        return String(flattened.prefix(60)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }

}
