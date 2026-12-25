import Foundation
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+AgentThreads.swift` | One contact's thread and what became of a message sent to them, asked of the Mac by the message's identity; the newest reading by its revision stays, however late an older one lands |

struct AgentThreadAnswer {
    enum Known { case yes, no, unsure }

    var accepted = false
    var known: Known?
    var standing: ContactMessageStanding?
    var effects: FaceEffects?
    var message: String?
    var facts: PartFace.Value?
    var refreshIssue: String?
}

extension iCloudSyncEngine {
    func agentThreadAction(id: String, text: String? = nil, message: String? = nil, sessionID: String? = nil) async throws -> AgentThreadAnswer {
        let lifecycle = lifecycleGeneration, begun = Date()
        var payload = ["id": id]
        payload["message_id"] = message
        if let text {
            guard let session = ChatStore.cleanSessionID(sessionID) else {
                throw SyncError.persistence("Open a chat before sending to an agent.")
            }
            payload["text"] = text; payload["session_id"] = session
        }
        let response = try await sendActionAndWait(
            .make(action: text == nil ? "get_agent_thread" : "send_agent_message", payload: payload))
        var answer = Self.agentAnswer(response)
        if !answer.accepted {
            do {
                _ = try requireSuccessfulActionResponse(response)
                answer.accepted = text != nil
            } catch {
                guard answer.facts != nil || answer.effects != nil else { throw error }
                throw WireFailure(code: response["status"] == "outcome_unknown" ? "contact_send_unconfirmed" : "contact_send_failed",
                    message: error.localizedDescription, cause: nil, effects: answer.effects ?? .unknown,
                    committed: answer.facts.map { [FaceCommittedField(id: "message_facts", value: $0)] })
            }
        }
        do {
            guard let raw = response["thread"] else {
                throw SyncError.persistence(response["refresh_failed"] ?? "The Mac did not return the agent thread.")
            }
            let thread = try await Task.detached(priority: .userInitiated) {
                try JSONDecoder().decode(MobileAgentThread.self, from: Data(raw.utf8))
            }.value
            guard lifecycle == lifecycleGeneration else { throw CancellationError() }
            takeAgentThread(thread, id: id, begun: begun)
        } catch {
            guard text != nil || answer.standing != nil || answer.known != nil else { throw error }
            answer.refreshIssue = error.localizedDescription
        }
        if answer.accepted, let message, lifecycle == lifecycleGeneration,
           answer.refreshIssue != nil || agentThreads[id]?.agent.unread != nil { keepSent(message, text: text, standing: answer.standing, to: id) }
        return answer
    }

    private func keepSent(_ message: String, text: String?, standing: ContactMessageStanding?, to id: String) {
        let unplaced = agentUnplaced[id]
        guard let words = text ?? (unplaced?.id == message ? unplaced?.text : nil),
              agentThreads[id]?.lines.contains(where: { $0.id == message }) != true,
              agentSent[id]?.contains(where: { $0.id == message }) != true else { return }
        var line = MobileAgentLine(id: message, speaker: "You", text: words, at: Date().timeIntervalSince1970)
        line.standing = standing
        agentSent[id, default: []].append(line)
    }

    private static func agentAnswer(_ response: [String: String]) -> AgentThreadAnswer {
        func read<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
            response[key].flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
        }
        let known: AgentThreadAnswer.Known? = switch response["message_known"] {
        case "true": .yes
        case "false": .no
        case nil: nil
        default: .unsure
        }
        return AgentThreadAnswer(accepted: response["accepted"] == "true", known: known,
            standing: read("standing", ContactMessageStanding.self), effects: response["effects"].flatMap(FaceEffects.init(rawValue:)),
            message: response["message"], facts: read("message_facts", PartFace.Value.self))
    }

    private func takeAgentThread(_ thread: MobileAgentThread, id: String, begun: Date) {
        let shown = Set(thread.lines.map(\.id))
        agentSent[id]?.removeAll { shown.contains($0.id) || thread.agent.unread == nil && $0.at < begun.timeIntervalSince1970 }
        if let revision = thread.agent.revision {
            guard revision >= agentNewest[id]?.revision ?? revision else { return }
            agentNewest[id] = thread.agent.summary
        } else {
            guard (thread.lines.last?.at ?? 0) >= (agentThreads[id]?.lines.last?.at ?? 0) else { return }
        }
        agentThreads[id] = thread
        if let index = helpersSnapshot?.agents.firstIndex(where: { $0.id == id }) {
            helpersSnapshot?.agents[index] = thread.agent.summary
        }
    }

    func newestAgents(_ incoming: [MobileAgentRow]) -> [MobileAgentRow] {
        incoming.map { row in
            guard let revision = row.revision else { return row }
            if let newest = agentNewest[row.id], revision < newest.revision ?? revision { return newest }
            agentNewest[row.id] = row
            return row
        }
    }

    func isBehind(_ thread: MobileAgentThread?, _ listed: MobileAgentRow?) -> Bool {
        guard let listed else { return false }
        guard let thread else { return true }
        guard let held = thread.agent.revision, let told = listed.revision else { return thread.agent.summary != listed.summary }
        return held < told
    }
}
