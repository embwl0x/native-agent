import Foundation
import SenseCore
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `NativeAgentEngine+DeviceSyncHelpers.swift` | `botsShelfRead`, the phone's helpers snapshot and one agent thread: read alone, a sent message found by its identity without sending, or the user's words sent through the door once per message, answered by that exchange whether or not the thread could be read again |

extension NativeAgentEngine {
    public func deviceHelpersSnapshot() async throws -> MobileHelpersSnapshot {
        let root = dataRoot
        let records = try await botsShelfRead()
        return try await Task.detached(priority: .utility) {
            let agents = try await AgentContactThreads.mobileAgents(root: root, contacts: self.contacts)
            var snapshot = MobileHelpersSnapshot()
            for record in records.prefix(100) {
                let standing = record.standing
                var row = MobileHelperRow(id: record.id, name: record.definition.name,
                    status: record.statusWord(using: standing),
                    paused: record.definition.paused,
                    canPause: record.definition.canPause)
                row.revision = record.definition.updatedAt.timeIntervalSinceReferenceDate
                row.standing = standing.line
                do {
                    if let latest = standing.lastCompleted {
                        let preview = try await ExperienceStore.at(root).experience(latest.id.uuidString)?.face?.words
                        row.resultID = latest.id.uuidString
                        row.resultPreview = preview.map {
                            MobileDeskProjectionBounds.clipped($0, to: 160)
                        }
                    }
                } catch { row.resultPreview = "Its last reply couldn’t be read." }
                snapshot.helpers.append(row)
            }
            snapshot.agents = agents.prefix(100).map(\.summary)
            snapshot.truncated = records.count > 100 || agents.count > 100
            return snapshot
        }.value
    }

    public func deviceAgentThreadAction(action: String, payload: [String: String], device: String) async throws -> [String: String] {
        guard let id = payload["id"] else { throw HelperRemoteError.invalid }
        let message = payload["message_id"], sends = action == "send_agent_message"
        var answer: [String: String] = [:], unsure = false
        if sends { answer = try await sendFromPhone(to: id, message: message, payload: payload, device: device) }
        else {
            unsure = message.map { id in phoneSends.withLock { $0.contains(id) } } ?? false
            do { answer = try await phoneMessage(to: id, message: message, exchange: payload["exchange"]) } catch { unsure = true }
        }
        guard !sends || answer["accepted"] == "true" else { return answer }
        do {
            guard var thread = try await phoneThread(id) else { throw HelperRemoteError.contact }
            if answer["standing"] == nil, let message, let standing = thread.lines.last(where: { $0.id == message })?.standing {
                answer["standing"] = try Self.wire(standing)
            }
            thread.messageFacts = try answer["message_facts"].map { try JSONDecoder().decode(PartFace.Value.self, from: Data($0.utf8)) }
            answer["thread"] = try Self.wire(thread)
        } catch {
            guard sends || message != nil else { throw error }
            answer["refresh_failed"] = error.localizedDescription
        }
        if !sends, message != nil { answer["message_known"] = answer["standing"] != nil ? "true" : unsure ? "unsure" : "false" }
        answer["status"] = "ok"
        return answer
    }

    private func phoneThread(_ id: String) async throws -> MobileAgentThread? {
        let root = dataRoot
        return try await Task.detached(priority: .utility) {
            try await AgentContactThreads.mobileThread(id, root: root, contacts: self.contacts)
        }.value
    }

    private func phoneMessage(to id: String, message: String?, exchange: String?) async throws -> [String: String] {
        let root = dataRoot
        return try await Task.detached(priority: .userInitiated) { () throws -> [String: String] in
            if let known = try AgentMessageStanding.find(message: message, exchange: exchange, root: root) {
                return try Self.answer(known.exchange, known.standing)
            }
            guard let message, let known = try AgentMessageStanding.find(message: message, to: id, root: root) else { return [:] }
            return try Self.answer(known.exchange, known.standing)
        }.value
    }

    private func sendFromPhone(to id: String, message: String?, payload: [String: String], device: String) async throws -> [String: String] {
        guard let text = payload["text"], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let session = payload["session_id"] else { throw HelperRemoteError.session }
        if let message, !phoneSends.withLock({ $0.insert(message).inserted }) {
            return ["status": "outcome_unknown", "effects": FaceEffects.unknown.rawValue, "message": "This message is still on its way."]
        }
        defer { if let message { phoneSends.withLock { _ = $0.remove(message) } } }
        do {
            let already = try await phoneMessage(to: id, message: message, exchange: nil)
            if !already.isEmpty { return already }
        } catch {
            return ["status": "outcome_unknown", "effects": FaceEffects.unknown.rawValue,
                    "message": "Nothing went out just now: I can’t tell whether this message was already sent. " + error.localizedDescription]
        }
        let loaded = await contacts.loaded, issue = await contacts.loadError
        if !loaded || issue != nil { _ = try await contacts.refresh() }
        var input: [String: PartFace.Value] = ["agent": .string(id), "value": .string(text), "session": .string(session)]
        if let message { input["message_id"] = .string(message) }
        let outcome: FaceActOutcome
        do {
            outcome = try await tools.personTap(PartFace.Call("agent.send", input), PartFaces.Tap(page: "agents", row: id, action: "agent.send",
                door: "phone", device: device, chat: nil, decided: true))
        } catch let refused as PartCallError {
            return ["status": "error", "effects": FaceEffects.none.rawValue, "message": refused.message]
        }
        func kept(_ field: String) -> PartFace.Value? { outcome.committed?.first { $0.id == field }?.value }
        let exchange = kept("exchange")?.stringValue
        var answer = (try? await phoneMessage(to: id, message: message, exchange: exchange)) ?? [:]
        if answer.isEmpty {
            if outcome.unresolved || outcome.failure != nil {
                answer = ["status": outcome.unresolved ? "outcome_unknown" : "error", "effects": outcome.effects.rawValue,
                          "message": outcome.failure?.localizedDescription ?? outcome.words ?? "I can’t tell whether this was sent."]
            } else { answer = ["status": "ok", "accepted": "true"] }
            answer["exchange"] = exchange
        }
        answer["message_facts"] = try kept("message_facts").map(Self.wire)
        return answer
    }

    private static func answer(_ exchange: String, _ standing: AgentMessageStanding) throws -> [String: String] {
        var answer = ["exchange": exchange, "standing": try wire(standing.shown)]
        if let failure = sendFailure(standing) {
            answer["status"] = failure.effects == .none ? "error" : "outcome_unknown"
            answer["effects"] = failure.effects.rawValue
            answer["message"] = failure.message
        } else {
            answer["status"] = "ok"
            answer["accepted"] = "true"
        }
        return answer
    }

    private static func wire(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
}

private let phoneSends = Mutex<Set<String>>([])

private enum HelperRemoteError: LocalizedError {
    case invalid, contact, session
    var errorDescription: String? {
        switch self {
        case .invalid: "Name the agent this thread is with."
        case .contact: "This agent is no longer reachable. Refresh the Agents page."
        case .session: "Open a chat before sending to an agent. Messages must be between 1 and 16,000 characters."
        }
    }
}

extension NativeAgentEngine {
    public func botsShelfRead(unattendedChanged: @MainActor (Bool) -> Void = { _ in }) async throws -> [BotsShelfRecord] {
        let root = dataRoot
        let timing = try await bots.effectiveSchedule()
        await unattendedChanged(timing.unattended)
        return try await Task.detached(priority: .userInitiated) {
            try BotsShelfRecord.read(root: root, timing: timing)
        }.value
    }
}
