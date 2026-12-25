import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `ChatGPTDotConversation.swift` | `ChatGPTDotConversation`, `refresh`, `conversation`, `TurnAdmission` |

actor ChatGPTDotConversation {
    let dataRoot: URL
    let engine: NativeAgentEngine.Reference
    private var pull: Task<JSONValue, Error>?
    private var retired = false
    private var pendingMessages: [JSONValue] = []
    private struct Admission: Codable, Sendable, Equatable {
        var lifeID: String?
        let message: JSONValue
        var started = false
        var failed: String?
    }
    private struct AdmissionWork { var task: Task<Void, Never>? }
    private var admissionTasks: [String: AdmissionWork] = [:]
    private var generation = UUID()
    private var recoveryAttempted = false

    init(dataRoot: URL, engine: NativeAgentEngine.Reference) {
        self.dataRoot = dataRoot
        self.engine = engine
    }

    func resumeAdmissions() async throws {
        guard !recoveryAttempted, !Task.isCancelled else { return }
        retired = false
        recoveryAttempted = true
        let generation = generation
        do {
            for peer in try AgentPeerStore(dataRoot: dataRoot).list() where ChatGPTDotIPCTransport.owns(peer) {
                do {
                    for (id, admission) in try admissions(peer: peer.id)
                        where try admission.started && DataRootLife.isCurrent(admission.lifeID, in: dataRoot)
                            && admissionTasks[peer.id + ":" + id] == nil {
                        if admission.failed == nil {
                            try updateAdmissions(peer: peer.id) { $0[id] = Admission(lifeID: admission.lifeID,
                                message: admission.message, started: true, failed: "The app stopped before it finished.") }
                        }
                    }
                    if try admissions(peer: peer.id).values.contains(where: { !$0.started && $0.failed == nil }) {
                        _ = try await append([], peer: peer, recovery: generation)
                        guard self.generation == generation else { return }
                        try Task.checkCancellation()
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { nativeLog("Dot's saved replies for %@ were not resumed: %@", peer.name, error.localizedDescription) }
            }
        } catch {
            if self.generation == generation { retireSubscriptions() }
            throw error
        }
        guard self.generation == generation else { return }
        if Task.isCancelled { retireSubscriptions(); return }
    }

    func stopSubscriptions() async {
        retired = true
        let pull = pull
        let admissions = admissionTasks.values.compactMap(\.task)
        retireSubscriptions()
        pull?.cancel()
        for task in admissions { task.cancel() }
        _ = try? await pull?.value
        for task in admissions { await task.value }
    }

    private func retireSubscriptions() {
        recoveryAttempted = false
        generation = UUID()
    }

    private func isCurrent(_ generation: UUID) -> Bool {
        self.generation == generation && recoveryAttempted && !retired
    }

    private func savedAdmissions(peer: String) -> Kept<[String: Admission]> {
        .at(dataRoot.appendingPathComponent("agent-conversations/dot-admission-\(peer).json"), empty: [:], form: .json())
    }

    private func admissions(peer: String) throws -> [String: Admission] {
        try endingEarlierLives(savedAdmissions(peer: peer).read(.startOver))
    }

    private func endingEarlierLives(_ admissions: [String: Admission]) throws -> [String: Admission] {
        var saved = admissions
        for id in Array(saved.keys) where try !DataRootLife.isCurrent(saved[id]?.lifeID, in: dataRoot) {
            saved[id]?.started = true
            saved[id]?.failed = DataRootLife.stoppedReason
        }
        return saved
    }

    private func updateAdmissions(peer: String, _ mutate: (inout [String: Admission]) throws -> Void) throws {
        try savedAdmissions(peer: peer).edit(.startOver) { saved in
            saved = try endingEarlierLives(saved)
            try mutate(&saved)
        }
    }

    private func startAdmission(id: String, peer: String) throws {
        try updateAdmissions(peer: peer) { saved in
            guard saved[id]?.started == false else { throw AgentConversationStore.Failure(message: "Dot's reply has already started admission.") }
            saved[id]?.started = true
        }
    }

    func refresh(sessionID: String) async throws -> Bool {
        guard let peer = try AgentPeerStore(dataRoot: dataRoot).list().first(where: {
            ChatGPTDotIPCTransport.owns($0) && principal($0).storedConversation("mcp-" + $0.id) == sessionID
        }) else { return false }
        let tools = try engine.resolve().bridgeToolDispatchClient(fileAccess: "read_only", verifiedSessionId: sessionID, conversation: .init())
        var turn = Turn(dataRoot: dataRoot, session: sessionID)
        turn.verifiedSessionID = sessionID
        turn.envelope = .native("contact.refresh:" + peer.id)
        _ = try await tools.dispatch(tool: "agent_read", input: ["agent": .string("peer:" + peer.id)], surface: "chat", turn: turn, invocation: .init())
        return true
    }

    func conversation(turn: Turn?, root: URL, peer: AgentPeerContact, messages: [JSONValue], sent: String?,
        asked: String? = nil) async throws -> JSONValue {
        guard !retired else { throw CancellationError() }
        try Task.checkCancellation()
        guard root.standardizedFileURL == dataRoot.standardizedFileURL else {
            throw AgentConversationStore.Failure(message: "Dot's conversation belongs to another app data root.")
        }
        if let sent {
            guard let turn else { throw AgentConversationStore.Failure(message: "A contact send requires its originating turn.") }
            let session = principal(peer).storedConversation("mcp-" + peer.id)
            var clientID: String?
            if case .object(let receipt)? = messages.first, case .string(let id)? = receipt["client_user_message_id"] {
                clientID = id
            }
            let byPerson = turn.userInitiatedSend?.matches(["agent": .string("peer:" + peer.id), "text": .string(sent)]) == true
            try await engine.resolve().chatClient(profile: .bridge).appendAgentConversationSend(sessionID: session, text: sent,
                clientUserMessageID: clientID, byPerson: byPerson, messageID: clientID ?? UUID().uuidString, turn: turn)
            return .object(["status": .string("sent"), "sent": .bool(true)])
        }
        if let asked {
            let local = principal(peer).storedConversation("mcp-" + peer.id)
            let remote: JSONValue? = if case .object(let state) = try engine.resolve().agents.dotTransport.snapshot.readiness { state["conversation_id"] } else { nil }
            guard asked == local || .string(asked) == remote else {
                return .object(["status": .string("unavailable"), "sent": .bool(false), "reason": .string("invalid_conversation"),
                    "detail": .string("""
                        Dot has one conversation; use the conversation_id returned by Dot's read or Dot's current root. Omit it for a fresh read. \
                        Nothing was sent or read.
                        """)])
            }
        }
        for message in messages {
            guard case .object(let fields) = message, case .string? = fields["id"],
                  case .string? = fields["text"], case .string(let at)? = fields["at"],
                  NativeTimestampFormat.parseISO8601FractionalFirst(at) != nil else {
                throw AgentConversationStore.Failure(message: "Dot returned an unreadable room message.")
            }
            if !pendingMessages.contains(message) { pendingMessages.append(message) }
        }
        let result: JSONValue
        if let pull { result = try await pull.value } else {
            let task = Task { try await self.drain(peer: peer) }
            pull = task
            result = try await task.value
        }
        let last = try ContactThread.lines(dataRoot: dataRoot, owner: peer.id).last
        return AgentConversationView.dotReply(result, sentAt: last?.mine == true ? last?.at : nil, available: try engine.resolve().agents.dotTransport.snapshot.available)
    }

    static func sendFacts(id: String, agent: String, retained: Bool) -> JSONValue {
        let admission = MessageFacts.evidence("chatgpt_recipient_turn", id)
        let locator = retained ? MessageFacts.locator("agent.read", ["agent": .string(agent), "message_id": .string(id)]) : nil
        return MessageFacts.project(id: id, accepted: admission, reached: admission, readWith: locator)
    }

    private func drain(peer: AgentPeerContact) async throws -> JSONValue {
        defer { pull = nil }
        var result: JSONValue
        repeat {
            let messages = pendingMessages
            result = try await append(messages, peer: peer)
            pendingMessages.removeFirst(messages.count)
        } while !pendingMessages.isEmpty
        return result
    }

    private func principal(_ peer: AgentPeerContact) -> AgentBridgePrincipal {
        .init(id: peer.id, peerID: peer.id, elevated: peer.elevationAllowed, displayName: peer.name)
    }

    private func append(_ messages: [JSONValue], peer: AgentPeerContact,
                        recovery: UUID? = nil) async throws -> JSONValue {
        func checkRecovery() throws {
            guard !retired else { throw CancellationError() }
            try Task.checkCancellation()
            if let recovery, !isCurrent(recovery) || Task.isCancelled { throw CancellationError() }
        }
        try checkRecovery()
        let contacts = try AgentPeerStore(dataRoot: dataRoot).list()
        guard let peer = contacts.first(where: { $0.id == peer.id }),
              ChatGPTDotIPCTransport.owns(peer) else {
            throw AgentConversationStore.Failure(message: "Dot's contact is no longer connected.")
        }
        let principal = principal(peer), context = "mcp-" + peer.id
        let identity = AgentContactIdentity(contacts: contacts)
        let session = principal.storedConversation(context)
        let transcript = dataRoot.appendingPathComponent("chat/messages/\(session).jsonl")
        let saved = try await StandingTranscripts.saved(at: transcript).rows
        try checkRecovery()
        let replies = try replies(messages, rows: saved)
        var replyRows: [String: [HistoryChatMessage]] = [:], startedRuns: Set<String> = []
        for row in saved {
            if row.role == "user", let id = row.facts["origin"]?.objectValue?["replyTo"]?.stringValue, id.hasPrefix("dot-room:") {
                replyRows[id, default: []].append(row)
            }
            if let run = row.savedRunID, row.role != "user" { startedRuns.insert(run) }
        }
        var durableIDs = Set(replyRows.keys)
        let client = try engine.resolve().chatClient(profile: .bridge)
        var appended = false
        let pending = try admissions(peer: peer.id)
        let recovered = try pending.values.filter { !$0.started && $0.failed == nil }.map { admission -> (JSONValue, Date) in
            guard case .object(let fields) = admission.message, case .string(let at)? = fields["at"],
                  let date = NativeTimestampFormat.parseISO8601FractionalFirst(at) else {
                throw AgentConversationStore.Failure(message: "Dot returned an unreadable room message.")
            }
            return (admission.message, date)
        }.sorted { $0.1 < $1.1 }.map { $0.0 }
        var offered: Set<String> = []
        for message in recovered + replies {
            try checkRecovery()
            guard case .object(let fields) = message, case .string(let roomID)? = fields["id"],
                  case .string(let text)? = fields["text"] else {
                throw AgentConversationStore.Failure(message: "Dot returned an unreadable room message.")
            }
            let id = "dot-room:" + roomID
            let key = peer.id + ":" + id
            guard offered.insert(id).inserted, admissionTasks[key] == nil else { continue }
            if pending[id]?.started == true { continue }
            if durableIDs.contains(id), pending[id] == nil { continue }
            let failed = pending[id]?.failed
            if failed != nil { continue }
            let lifeID = try DataRootLife.current(in: dataRoot)
            let savedRows = replyRows[id] ?? []
            let attribution: MessageAttribution? = if let row = savedRows.first {
                .recorded(in: row.facts)
            } else {
                .contact(credential: peer.id, via: peer.transport.rawValue, conversationID: context, replyTo: nil, identity: identity)
            }
            let turn = AgentContactTurn(taskID: UUID().uuidString, context: context, requestID: id, principal: principal,
                parts: [.text(text)],
                attribution: attribution, footer: FramedReply.dotNote, bindRun: { _, _ in try await self.startAdmission(id: id, peer: peer.id) })
            let request = principal.turnRequest(context: context, plain: text, messageID: id, originID: id,
                footer: FramedReply.dotNote, attribution: attribution)
            if pending[id] == nil { try updateAdmissions(peer: peer.id) { $0[id] = Admission(lifeID: lifeID, message: message) } }
            var enqueued: EnqueuedUserMessage?
            if !savedRows.isEmpty, failed == nil {
                guard savedRows.count == 1, let run = savedRows[0].savedRunID else {
                    throw AgentConversationStore.Failure(message: "Dot's saved reply has no unique enqueued turn.")
                }
                if startedRuns.contains(run) {
                    try startAdmission(id: id, peer: peer.id)
                    continue
                }
                enqueued = .init(sessionId: session, runId: run)
            }
            admissionTasks[key] = AdmissionWork()
            let accepted: EnqueuedUserMessage
            do {
                if let enqueued { accepted = enqueued }
                else { accepted = try await request.enqueue(on: client) }
            } catch { admissionTasks.removeValue(forKey: key); throw error }
            durableIDs.insert(id)
            do { try checkRecovery() }
            catch { admissionTasks.removeValue(forKey: key); throw error }
            let root = dataRoot
            admissionTasks[key] = AdmissionWork(task: Task {
                defer { admissionTasks.removeValue(forKey: key) }
                guard !retired, !Task.isCancelled else { return }
                var failed: String?
                do {
                    let outcome = try await AgentContactRuntime.run(turn, client: client, dataRoot: root,
                                                                   enqueued: accepted, emit: { _ in })
                    if outcome.state == .failed {
                        failed = outcome.detail ?? "The turn did not finish."
                    }
                } catch is CancellationError { return } catch {
                    failed = error.localizedDescription
                    nativeLog("Dot admission failed: %@", error.localizedDescription)
                }
                do { try updateAdmissions(peer: peer.id) { $0[id] = failed.map { Admission(lifeID: lifeID,
                    message: message, started: true, failed: $0) } } }
                catch { nativeLog("Dot admission could not be saved: %@", error.localizedDescription); return }
            })
            appended = true
        }
        if appended {
            AgentPeerStore(dataRoot: dataRoot).recordProof(peerID: peer.id, inbound: true)
        }
        return .object(["status": .string("ready"), "agent": .string(peer.name), "agent_id": .string("peer:" + peer.id),
                        "conversation_id": .string(session)])
    }

    private func replies(_ messages: [JSONValue], rows: [HistoryChatMessage]) throws -> [JSONValue] {
        let sentIDs = Set(rows.filter { $0.row.savedSource == "agent-bridge" }.compactMap(\.row.line.sendID))
        let timeline = try messages.map { message -> (JSONValue, [String: JSONValue], Date) in
            guard case .object(let fields) = message, case .string(let at)? = fields["at"],
                  let date = NativeTimestampFormat.parseISO8601FractionalFirst(at) else {
                throw AgentConversationStore.Failure(message: "Dot returned an unreadable room message.")
            }
            return (message, fields, date)
        }.sorted { $0.2 < $1.2 }
        var afterSend: Date?
        var replies: [JSONValue] = []
        let recipient = PersonaCompiler.agentDisplayName(dataRoot: dataRoot)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for (message, fields, date) in timeline {
            if fields["kind"] == .string("user") {
                let ownSend: Bool
                if case .string(let id)? = fields["client_id"], sentIDs.contains(id) {
                    ownSend = true
                } else { ownSend = false }
                afterSend = ownSend ? date : nil
            } else if fields["kind"] == .string("dot") {
                let text = (fields["text"].flatMap { if case .string(let t) = $0 { return t }; return nil } ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let address = text.hasPrefix("@") ? String(text.dropFirst()) : text
                let boundary = address.dropFirst(recipient.count).first
                let addressed = !recipient.isEmpty && address.hasPrefix(recipient)
                    && (boundary == nil || boundary?.isWhitespace == true || boundary?.isPunctuation == true)
                if addressed || afterSend.map({ date > $0 }) == true { replies.append(message) }
            }
        }
        return replies
    }

}
