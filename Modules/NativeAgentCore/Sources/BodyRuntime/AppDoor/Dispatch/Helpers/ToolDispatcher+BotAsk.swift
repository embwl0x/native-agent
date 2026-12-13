import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+BotAsk.swift` | Held helper conversation and progress |

extension ToolDispatcher {
    func standingBotAsk(turn: Turn, invocation: ChatToolInvocation, args: BotAskArgs, definitions: BotDefinitionStore,
        progress: BotCallProgress) async throws -> JSONValue {
        let question = try botString(args.question, field: "question")
        let botID = try botReference(args.id, definitions: definitions, dataRoot: dataRoot, question: question)
        guard allowsCanonicalBodyTools else { throw BotRunnerError.notPermitted }
        guard let standingBotRunner else { throw StandingBotsError.invalidValue("Bot chat is unavailable.") }
        _ = try definitions.get(botID)
        progress.writeStarted = true
        let outcome = try await standingBotRunner.ask(
            bot: botID, question: question, parent: turn, scope: .init(ancestry: invocation.botAncestry))
        let status = outcome.runtimeStatus
        let wire: String
        switch status {
        case .completed: wire = "completed"
        case .failed: wire = "failed"
        case .stopped: wire = "stopped"
        case .interrupted: wire = "interrupted"
        case .waitingForApproval: wire = "waiting_approval"
        case .waitingOnPerson: wire = "waiting_on_you"
        }
        var result: [String: JSONValue] = [
            "answer": .string(outcome.actualReply), "status": .string(wire),
            "entry_id": .string(outcome.id.uuidString),
        ]
        if status != .completed, let detail = outcome.statusDetail ?? outcome.uncertainties.first {
            result["detail"] = .string(detail)
        }
        if let sessionID = outcome.sessionID, !sessionID.isEmpty {
            result["session_id"] = .string(sessionID)
        }
        if let approvalID = outcome.approvalID, !approvalID.isEmpty {
            result["approval_id"] = .string(approvalID)
        }
        let artifacts = outcome.artifacts ?? []
        if !artifacts.isEmpty {
            let shown = artifacts.prefix(8)
            result["artifacts"] = .array(shown.map { artifact in
                var row: [String: JSONValue] = [
                    "name": .string(artifact.name), "path": .string(artifact.path),
                ]
                if let type = artifact.type { row["type"] = .string(type) }
                if let mime = artifact.mime { row["mime"] = .string(mime) }
                if let bytes = artifact.byteSize { row["byte_size"] = .int(Int64(bytes)) }
                return .object(row)
            })
            if artifacts.count > shown.count {
                result["artifacts_truncated"] = .int(Int64(artifacts.count - shown.count))
            }
        }
        result["shelf_entry"] = .object([
            "tool": .string("shelf_entry"), "id": .string(outcome.id.uuidString),
        ])
        applyBotShelfProvenance(sources: outcome.sources ?? [], turn: turn, fields: &result)
        return .object(result)
    }
}
