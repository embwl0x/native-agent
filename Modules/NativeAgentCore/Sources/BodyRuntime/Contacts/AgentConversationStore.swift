import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
import SenseCore
import os
// Blueprint: | `AgentConversationStore.swift` | Retained conversation identity, send evidence and ordered admission of sends and reports to a caller. |



public struct AgentConversationStore: Sendable {
    public let fileURL: URL
    public init(dataRoot: URL) { fileURL = dataRoot.appendingPathComponent(Self.relativePath) }

    public struct Failure: Error, LocalizedError, Sendable {
        public let message: String
        public var effects: ToolFailureError.Effects = .none
        public var isMovedOn = false
        package init(message: String) { self.message = message }
        package static var movedOn: Failure {
            var failure = Failure(message: "This conversation has moved on; the older result was not applied.")
            failure.isMovedOn = true
            return failure
        }
        public var errorDescription: String? { message }
    }

    public func records() throws -> [AgentConversationRecord] {
        try records(reconcilingApprovals: true)
    }

    func records(reconcilingApprovals: Bool) throws -> [AgentConversationRecord] {
        try locked { rows, committed in
            if reconcilingApprovals, try reconcileDeniedApprovals(&rows) { try save(rows, committed: committed) }
            return rows
        }
    }

    struct StaleSend: Error {
        let agent: String
        let name: String
        let exchange: AgentConversationExchange
        let later: [AgentConversationExchange]
    }

    func continuingSend(_ id: String, scope: String, turn: Turn, peer: AgentPeerContact?) throws -> AgentConversationRecord? {
        try locked { rows, committed in
            guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
            let row = rows[index]
            try Self.requireCurrentSend(agent: row.agent, name: row.name, record: id, conversation: Self.destination(row.conversationID, peer: peer),
                in: rows, scope: scope, turn: turn, peer: peer)
            if try reconcileDeniedApprovals(&rows) { try save(rows, committed: committed) }
            return rows[index]
        }
    }

    private static func destination(_ requested: String?, peer: AgentPeerContact?) -> String? {
        guard let peer else { return requested }
        if peer.transport == .grokBot { return requested ?? GrokBotRoute.conversation(peer: peer.id) }
        return ToolDispatcher.hostPullConversation(peer: peer, requested: requested) ?? requested
    }

    private static func requireCurrentSend(agent: String, name: String, record: String?, conversation: String?,
                                           in rows: [AgentConversationRecord], scope: String, turn: Turn?, peer: AgentPeerContact?) throws {
        guard let turn else { return }
        if let peer, turn.verifiedSessionID == scope, agent == "peer:" + peer.id,
           let conversation, ownThread(scope: scope, agent: agent) == conversation,
           ToolDispatcher.hostPullConversation(peer: peer, requested: conversation) == conversation { return }
        let seen = turn.seenAgentExchanges
        var unseen: [AgentConversationExchange] = []
        for row in rows {
            let sameConversation: Bool = conversation != nil && row.agent == agent && row.conversationID == conversation
            guard row.id == record || sameConversation else { continue }
            for exchange in row.exchanges ?? [] {
                guard exchange.byPerson != true, let from = exchange.scopeSessionID, from != scope,
                      exchange.sentAt > turn.startedAt, !seen.contains(exchange.id) else { continue }
                unseen.append(exchange)
            }
        }
        unseen.sort { $0.sentAt < $1.sentAt }
        if let exchange = unseen.first {
            throw StaleSend(agent: agent, name: name, exchange: exchange, later: Array(unseen.dropFirst()))
        }
    }

    public func recordsUnlocked() throws -> [AgentConversationRecord] { try loadCommitted() }

    func namedLabels(for agents: Set<String>) throws -> [String: Set<String>] {
        guard !agents.isEmpty else { return [:] }
        return try loadCommitted().reduce(into: [:]) { labels, row in
            guard agents.contains(row.agent), row.takenName == true else { return }
            labels[row.agent, default: []].insert(row.label)
        }
    }

    private static func unnamedLabel(_ id: String) -> String { "Conversation " + String(id.prefix(8)) }

    public func find(scopeSessionID: String, agent: String, label: String?, in snapshot: [AgentConversationRecord]? = nil) throws -> AgentConversationRecord? {
        let rows = try snapshot ?? records()
        return try select(rows, scope: scopeSessionID, agent: agent, label: label)
            ?? (label == nil && Self.ownThread(scope: scopeSessionID, agent: agent) != nil ? nil : try Self.continuing(rows, agent: agent, label: label))
    }

    package enum ConversationIdentity: Sendable {
        case session([String: JSONValue])
        case agent(AgentConversationRecord)
    }

    package func resolveConversation(_ id: String, scope: String? = nil, matchingTitle: Bool = false) throws -> ConversationIdentity? {
        let session = Result { try SessionConversation.checkedRow(id, dataRoot: root) }
        if case .success(let row?) = session { return .session(row) }
        if let row = Self.conversation(id, scope: scope, in: try records()) { return .agent(row) }
        _ = try session.get()
        if matchingTitle, let row = try SessionConversation.checkedRow(id, dataRoot: root, matchingTitle: true) { return .session(row) }
        return nil
    }

    static func conversation(_ id: String, scope: String?, in rows: [AgentConversationRecord]) -> AgentConversationRecord? {
        preferredConversation(id, scope: scope, in: conversationMatches(id, in: rows).map(\.row))
    }

    private static func conversationMatches(_ id: String, in rows: [AgentConversationRecord]) -> [(row: AgentConversationRecord, direct: Bool)] {
        rows.compactMap { row in
            if row.id == id || row.conversationID == id { return (row, true) }
            guard row.agent.hasPrefix("peer:"),
                  ContactThread.session(owner: String(row.agent.dropFirst(5)), conversation: row.conversationID) == id else { return nil }
            return (row, false)
        }
    }

    private static func preferredConversation(_ id: String, scope: String?, in rows: [AgentConversationRecord]) -> AgentConversationRecord? {
        rows.max {
            ($0.id == id ? 1 : 0, $0.scopeSessionID == scope ? 1 : 0, $0.updatedAt)
                < ($1.id == id ? 1 : 0, $1.scopeSessionID == scope ? 1 : 0, $1.updatedAt)
        }
    }

    func selectConversationID(_ id: String, scope: String, agent: String?, in rows: [AgentConversationRecord])
        -> (agent: String?, record: Result<AgentConversationRecord?, Error>) {
        let matches = Self.conversationMatches(id, in: rows)
        let contact = agent ?? Self.preferredConversation(id, scope: scope, in: matches.map(\.row))?.agent
        return (contact, Result {
            guard let contact else { return nil }
            let exact = matches.filter { $0.direct && $0.row.agent == contact }.map(\.row)
            if exact.count > 1, exact.contains(where: { $0.id == id }) {
                throw Failure(message: "This conversation_id matches a record ID and another conversation's transport ID. "
                    + "Replace conversation_id with conversation set to the intended record ID: " + exact.map(\.id).joined(separator: ", "))
            }
            let candidates = exact.isEmpty ? rows.filter { $0.agent == contact && $0.label == id } : exact
            guard !candidates.isEmpty else { return nil }
            if let row = candidates.sorted(by: { $0.updatedAt > $1.updatedAt }).first(where: { row in
                (try? find(scopeSessionID: scope, agent: contact, label: row.label, in: rows))?.id == row.id
            }) { return row }
            throw Failure(message: "This conversation_id cannot select a saved conversation by label. "
                + "Replace conversation_id with conversation set to the intended record ID.")
        })
    }

    static func ownThread(scope: String, agent: String) -> String? {
        guard agent.hasPrefix("peer:") else { return nil }
        let owner = String(agent.dropFirst(5)), prefix = ContactThread.prefix(owner: owner)
        guard scope.hasPrefix(prefix), let held = ContactCaller.held(String(scope.dropFirst(prefix.count)), peer: owner) else { return nil }
        return ContactThread.session(owner: owner, conversation: held) == scope ? held : nil
    }

    static func heldName(_ conversation: String, agent: String, contact: String, in rows: [AgentConversationRecord]) -> String {
        takenName(conversation, agent: agent, in: rows)
            ?? ContactCaller(conversation: conversation, peer: String(agent.dropFirst(5))).map { $0.name(contact: contact) } ?? contact
    }

    static func takenName(_ conversation: String?, agent: String, in rows: [AgentConversationRecord]) -> String? {
        rows.first { $0.agent == agent && $0.conversationID == conversation && $0.takenName == true }?.label
    }

    public func take(_ name: String, conversation: String, contact: AgentPeerContact) throws {
        let agent = "peer:" + contact.id
        guard BridgeCore.validMCPSession(conversation), conversation != ContactCaller.shared(peer: contact.id) else {
            throw Failure(message: "Only a session that names its caller can take a name; nothing was named.")
        }
        try locked { rows, committed in
            let before = rows
            func named(_ row: AgentConversationRecord) -> Bool { row.label.caseInsensitiveCompare(name) == .orderedSame }
            if let other = rows.first(where: { row in
                row.agent == agent && named(row) && row.conversationID != conversation && Self.takenName(row.conversationID, agent: agent, in: rows) == nil
            }) {
                throw Failure(message: "“\(other.label)” already names another conversation with \(contact.name); take another name. Nothing was named.")
            }
            for i in rows.indices where rows[i].agent == agent && (rows[i].conversationID == conversation || named(rows[i])) {
                rows[i].label = name
                rows[i].conversationID = conversation
                rows[i].takenName = true
            }
            if !rows.contains(where: { $0.agent == agent && $0.conversationID == conversation }) {
                let id = UUID().uuidString.lowercased()
                var row = AgentConversationRecord(id: id, scopeSessionID: ContactThread.session(owner: contact.id, conversation: conversation),
                    agent: agent, name: contact.name, label: name, conversationID: conversation, phase: "ready", operationID: id,
                    updatedAt: Date(), sourceSurface: "agent-bridge", peerRouteFingerprint: Self.routeFingerprint(contact))
                row.lifeID = try DataRootLife.current(in: root)
                row.operationStartedAt = row.updatedAt
                row.takenName = true
                rows.append(row)
            }
            if rows != before { try save(rows, committed: committed) }
        }
    }

    static func matching(_ label: String?, in rows: [AgentConversationRecord]) -> [AgentConversationRecord] {
        guard let label else { return rows }
        if let exact = rows.first(where: { $0.id == label }) { return [exact] }
        return rows.filter { $0.label.caseInsensitiveCompare(label) == .orderedSame }
    }

    static func named(_ label: String, in rows: [AgentConversationRecord]) throws -> AgentConversationRecord? {
        let matches = matching(label, in: rows)
        guard Set(matches.map { $0.conversationID ?? $0.id }).count <= 1 else {
            throw Failure(message: "Choose a conversation: more than one is named “\(label)”; name it by id: "
                + matches.map(\.id).joined(separator: ", "))
        }
        return matches.max { $0.updatedAt < $1.updatedAt }
    }

    static func continuing(_ rows: [AgentConversationRecord], agent: String, label: String?) throws -> AgentConversationRecord? {
        if let label { return try named(label, in: rows.filter { $0.agent == agent }) }
        return rows.filter { row in
            guard row.agent == agent else { return false }
            let held = agent.hasPrefix("peer:") && ContactCaller.held(row.conversationID, peer: String(agent.dropFirst(5))) != nil
            return !held && (row.label == "Main" || row.selected)
        }.max { $0.updatedAt < $1.updatedAt }
    }

    public func begin(scopeSessionID: String, agent: String, name: String, label: String?, record: String? = nil,
                      fresh: Bool, sourceSurface: String, fingerprint: String?,
                      replyRoute: [String: String]?, message: String? = nil,
                      personInitiated: Bool = false, personMessageID: String? = nil,
                      supersedeWaiting: Bool = false, expectsReply: Bool? = nil,
                      reservation: String? = nil, messageID: String? = nil, steeredBy: [String], cause: String, ownWork: Bool,
                      continuingTurn: Turn? = nil, peer: AgentPeerContact? = nil, exactConversation: String? = nil,
                      resend: UserInitiatedSend.Resend? = nil) throws -> AgentConversationRecord {
        if let messageID, messageID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ToolFailureError("message_id must be a non-empty protocol message string.",
                argumentPath: "message_id", effects: .none)
        }
        guard !agent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure(message: "Name the contact this conversation is with. Nothing was sent.")
        }
        guard !scopeSessionID.isEmpty, scopeSessionID.utf8.count <= 256,
              label == nil || (label!.count <= 120 && !label!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) else {
            throw Failure(message: "Choose a short conversation name.")
        }
        return try locked { rows, committed in
            let ownHeld = label == nil ? Self.ownThread(scope: scopeSessionID, agent: agent) : nil
            var old: AgentConversationRecord?
            if agent.hasPrefix("bot-run:") {
                if let held = rows.first(where: {
                    $0.agent == agent && ($0.phase == "sending" || $0.phase == "waiting" && $0.automaticRead || $0.deliveryState == "delivering")
                }) {
                    throw BotRunConversation.Occupied(row: held.scopeSessionID == scopeSessionID ? held : nil)
                }
                old = try select(rows, scope: scopeSessionID, agent: agent, label: label)
            } else if let resend {
                guard !fresh, reservation == nil, personInitiated, record == resend.record,
                      let exact = rows.first(where: { $0.id == resend.record && $0.agent == agent }) else { throw Failure.movedOn }
                old = exact
            } else {
                old = try record.flatMap { id in rows.first { $0.id == id && $0.agent == agent } }
                    ?? select(rows, scope: scopeSessionID, agent: agent, label: label)
                    ?? (fresh || ownHeld != nil ? nil : try Self.continuing(rows, agent: agent, label: label))
            }
            let requested = fresh ? exactConversation : (old?.conversationID ?? ownHeld)
            let destination = continuingTurn == nil ? (fresh ? nil : requested) : Self.destination(requested, peer: peer)
            if !personInitiated, reservation == nil {
                try Self.requireCurrentSend(agent: agent, name: name, record: fresh ? nil : old?.id, conversation: destination,
                    in: rows, scope: scopeSessionID, turn: continuingTurn, peer: peer)
            }
            let reconciled = try reconcileDeniedApprovals(&rows)
            if reconciled {
                try save(rows, committed: committed)
                if let id = old?.id { old = rows.first { $0.id == id } }
            }
            if !fresh, let old, old.phase == "sending" || (old.phase == "waiting" && !supersedeWaiting) {
                throw Failure(
                    message: "This conversation is still waiting for its previous message. Open it to see the current state; do not send that message again.")
            }
            if !fresh, let old, let held = old.queueReservation, held != reservation {
                throw Failure(message: "A queued message on this conversation is going first; send again to queue behind it.")
            }
            if let reservation, fresh || old?.queueReservation != reservation
                || old?.queued?.contains(where: { $0.id == reservation }) != true {
                throw Failure(message: "That queued message was withdrawn before it went; nothing was sent.")
            }
            if !fresh, let old, old.peerRouteFingerprint != fingerprint {
                throw Failure(message: Self.routeChanged)
            }
            if fresh, label != nil, old != nil {
                throw Failure(message: "That conversation name is already in use. Choose a different name for a separate conversation.")
            }
            var row: AgentConversationRecord
            if !fresh, let old {
                row = old
                if let resend { try row.consumeHeld(resend, scope: scopeSessionID) }
                row.scopeSessionID = scopeSessionID
            } else {
                guard resend == nil else { throw Failure.movedOn }
                let id = UUID().uuidString.lowercased()
                row = AgentConversationRecord(id: id, scopeSessionID: scopeSessionID, agent: agent, name: name,
                    label: label ?? (fresh ? Self.unnamedLabel(id)
                        : ownHeld.map { Self.heldName($0, agent: agent, contact: name, in: rows) } ?? "Main"),
                    phase: "ready", operationID: id, updatedAt: Date(), sourceSurface: sourceSurface)
            }
            Self.absorbExchange(into: &row)
            let task = row.receiptField("needs_input") == .bool(true) ? row.receiptField("task_id") : nil
            row.receipt = task.map { .object(["task_id": $0]) }
            row.live = nil
            row.conversationID = destination
            row.operationID = reservation ?? UUID().uuidString.lowercased()
            row.lifeID = try DataRootLife.current(in: root)
            row.phase = "sending"
            row.updatedAt = Date()
            row.operationStartedAt = row.updatedAt
            let reserved = reservation.flatMap { id in row.queued?.first(where: { $0.id == id }) }
            let resumed = reservation.flatMap { id in row.exchanges?.first { $0.id == id && $0.status == "held" } }
            var exchange = resumed ?? .started(operationID: row.operationID, at: row.updatedAt, message: message, byPerson: personInitiated)
            if resumed == nil { exchange.scopeSessionID = scopeSessionID }
            exchange.turn = reserved?.cause ?? exchange.turn ?? cause
            exchange.ownWork = reserved?.ownWork ?? exchange.ownWork ?? ownWork
            exchange.sentRow = message.map { AgentConversationSentRow(text: $0) }
            exchange.messageID = messageID
            exchange.personMessageID = personInitiated ? personMessageID ?? reserved?.personMessageID ?? exchange.personMessageID : nil
            exchange.expectsReply = expectsReply
            exchange.replaces = resend?.item ?? exchange.replaces ?? reserved?.replaces
            exchange.phase = "sending"; exchange.status = "sending"; exchange.settledAt = nil
            (exchange.left, exchange.heard, exchange.why) = (nil, nil, nil)
            exchange.lifeID = row.lifeID
            row.exchanges = (row.exchanges ?? []).filter { $0.id != row.operationID } + [exchange]
            row.personInitiated = personInitiated ? true : nil
            row.expectsReply = expectsReply
            row.sourceSurface = sourceSurface
            row.peerRouteFingerprint = fingerprint
            row.replyRoute = replyRoute
            row.automaticRead = false
            row.readInput = nil
            row.deliveryState = nil
            row.deliveryRunID = nil
            row.nextReadAt = nil
            row.stop = nil
            row.notice = nil
            if let reservation, row.queueReservation == reservation {
                row.queued?.removeAll { $0.id == reservation }
                if row.queued?.isEmpty == true { row.queued = nil }
            }
            row.queueReservation = nil
            if let i = rows.firstIndex(where: { $0.id == row.id }) { rows[i] = row }
            else { rows.append(row) }
            try save(rows, committed: reconciled ? loadCommitted() : committed, birth: (row.operationID, steeredBy, cause))
            return row
        }
    }

    public func enqueue(id: String, scopeSessionID: String, text: String, byPerson: Bool, turn: Turn, arguments: [String: JSONValue]? = nil,
                        continuingTurn: Turn? = nil, peer: AgentPeerContact? = nil,
                        resend: UserInitiatedSend.Resend? = nil,
                        stillInFlight: (AgentConversationRecord) throws -> Bool) throws -> (AgentConversationRecord, AgentConversationQueued)? {
        guard !scopeSessionID.isEmpty, scopeSessionID.utf8.count <= 256 else {
            throw Failure(message: "The queued message needs its caller's conversation; nothing was queued.")
        }
        return try locked { rows, committed in
            guard let i = rows.firstIndex(where: { $0.id == id }) else { return nil }
            let row = rows[i]
            if !byPerson, let continuingTurn {
                try Self.requireCurrentSend(agent: row.agent, name: row.name, record: id, conversation: Self.destination(row.conversationID, peer: peer),
                    in: rows, scope: scopeSessionID, turn: continuingTurn, peer: peer)
            }
            guard try stillInFlight(rows[i]) else { return nil }
            if let resend {
                guard byPerson else { throw Failure.movedOn }
                try rows[i].consumeHeld(resend, scope: scopeSessionID)
            }
            guard (rows[i].queued ?? []).count < 20 else {
                throw Failure(message: "Twenty messages are already queued on this conversation; nothing more was added.")
            }
            var item = AgentConversationQueued(id: UUID().uuidString.lowercased(), scopeSessionID: scopeSessionID,
                                               text: text, queuedAt: Date(), turn: turn,
                                               byPerson: byPerson ? true : nil, arguments: arguments)
            item.lifeID = try DataRootLife.current(in: root)
            item.replaces = resend?.item
            item.personMessageID = byPerson ? turn.userInitiatedSend?.messageID : nil
            rows[i].queued = (rows[i].queued ?? []) + [item]
            rows[i].updatedAt = Date()
            try save(rows, committed: committed)
            return (rows[i], item)
        }
    }

    public func takeQueued(id: String, item: String, ready: (AgentConversationRecord) throws -> Bool) throws -> AgentConversationQueued? {
        try locked { rows, committed in
            guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].queueReservation == nil, try ready(rows[i]),
                  let head = rows[i].queued?.first(where: { $0.held == nil || $0.waitingForMac == true }),
                  head.held == nil, head.id == item else { return nil }
            if held.read(head.id).withdrawn != nil {
                rows[i].queued?.removeAll { $0.id == head.id }
                if rows[i].queued?.isEmpty == true { rows[i].queued = nil }
                try save(rows, committed: committed)
                return nil
            }
            rows[i].queueReservation = item
            try save(rows, committed: committed)
            return head
        }
    }

    public func releaseReservation(id: String, item: String) throws -> Bool {
        try locked { rows, committed in
            guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].queueReservation == item else { return false }
            rows[i].queueReservation = nil
            try save(rows, committed: committed)
            return true
        }
    }

    public func refuseQueued(id: String, item: AgentConversationQueued, reason: String, reserved: Bool = false) throws {
        let saved: (row: AgentConversationRecord, item: AgentConversationQueued)? = try locked { rows, committed in
            guard let i = rows.firstIndex(where: { $0.id == id }) else {
                throw Failure(message: "The refused message's conversation is missing; its settlement could not be saved.")
            }
            guard !reserved || rows[i].queueReservation == item.id,
                  var queued = rows[i].queued,
                  let j = queued.firstIndex(where: { $0.id == item.id }) else { return nil }
            queued[j].held = reason
            queued[j].waitingForMac = nil
            rows[i].queued = queued
            if rows[i].queueReservation == item.id { rows[i].queueReservation = nil }
            if rows[i].operationID == item.id, rows[i].sendEvidence["reason"] == .string("mac_busy") {
                rows[i].receipt = .object(["status": .string("not_sent"), "sent": .bool(false), "terminal": .bool(true),
                    "detail": .string(reason)])
            }
            rows[i].updatedAt = Date()
            try save(rows, committed: committed)
            return (rows[i], queued[j])
        }
        if let saved, saved.item.byPerson != true {
            let scope = saved.item.scopeSessionID ?? saved.row.scopeSessionID
            guard !scope.isEmpty else {
                throw Failure(message: "Message \(saved.item.id) was not sent, but its queued caller is missing; "
                    + "its refusal notice could not be returned.")
            }
            Self.returnNews(saved.row, scope: scope, once: Self.notSentOnce + saved.item.id, answering: saved.item.id,
                words: saved.row.name + ": " + TurnSecretRedactor.redactText(reason),
                dataRoot: root)
        }
    }

    public func holdForMac(id: String, operation: String, text: String, conversation: String?, detail: String, turn: Turn) throws {
        try locked { rows, committed in
            guard let i = rows.firstIndex(where: { $0.id == id && $0.operationID == operation }),
                  rows[i].phase == "sending" || AgentConversationSession.backgroundSend(rows[i]),
                  let started = rows[i].exchanges?.first(where: { $0.id == operation })?.sentAt else {
                throw Failure(message: "The conversation moved on; no waiting message was saved.")
            }
            let args: [String: JSONValue] = ["expects_reply": .bool(rows[i].awaitsReply)]
            if let conversation { rows[i].conversationID = conversation }
            var item = AgentConversationQueued(id: operation, scopeSessionID: rows[i].scopeSessionID, text: text,
                queuedAt: started, turn: turn,
                byPerson: rows[i].personInitiated, arguments: args,
                held: detail + " Waiting for the Mac to be free; it will go then.")
            item.lifeID = rows[i].lifeID
            item.waitingForMac = true
            let exchange = rows[i].exchanges?.first(where: { $0.id == operation })
            item.replaces = exchange?.replaces
            item.personMessageID = exchange?.personMessageID
            rows[i].queued = [item] + (rows[i].queued ?? []).filter { $0.id != operation }
            try save(rows, committed: committed)
        }
    }

    public func settleExchange(id: String, exchange: String, reply: String?, receipt: JSONValue? = nil) throws {
        try locked { rows, committed in
            guard let i = rows.firstIndex(where: { $0.id == id }), var history = rows[i].exchanges,
                  let j = history.firstIndex(where: { $0.id == exchange }) else {
                throw Failure(message: "This conversation exchange is no longer retained; its reply was not saved.")
            }
            let before = rows[i]
            if rows[i].operationID == exchange, let receipt {
                rows[i].receipt = receipt
                rows[i].phase = reply == nil ? "attention" : "ready"
                rows[i].automaticRead = false; rows[i].nextReadAt = nil
                rows[i].exchanges = history
                Self.absorbExchange(into: &rows[i])
                rows[i].updatedAt = Date()
            } else {
                if history[j].replied { return }
                if let reply { history[j].take(reply: reply) }
                if case .object(let fields)? = receipt {
                    history[j].replyEvidenceID = reply == nil ? nil : fields["reply_evidence_id"]?.nonblankString
                    if case .string(let entryID)? = fields["entry_id"] { history[j].resultID = UUID(uuidString: entryID) }
                    if case .string(let partial)? = fields["partial_reply"] {
                        history[j].partialReply = partial
                    }
                    if case .string(let status)? = fields["status"] { history[j].status = status }
                } else { history[j].status = "answered" }
                history[j].phase = reply != nil ? "ready" : "attention"
                history[j].settledAt = Date()
                rows[i].exchanges = history
            }
            try save(rows, committed: committed)
            noteReplies(was: before, now: rows[i], from: rows[i].agent,
                        answer: reply.map { (exchange, $0, receipt?.objectValue?["reply_from"]?.stringValue) }, retained: receipt.flatMap {
                            if case .object(let fields) = $0, fields["reply_location"] != nil { exchange } else { nil }
                        })
        }
    }

    @discardableResult public func dropUnsettleable(dot: Set<String>, saved: Set<String>) throws -> Int {
        try locked { rows, committed in
            let dropped = rows.filter { row in
                if dot.contains(row.agent) { return true }
                guard row.agent.hasPrefix("peer:"), !saved.contains(row.agent) else { return false }
                return ["sending", "waiting"].contains(row.phase) || !(row.queued ?? []).isEmpty || row.queueReservation != nil
            }
            guard !dropped.isEmpty else { return 0 }
            let ids = Set(dropped.map(\.id))
            try save(rows.filter { !ids.contains($0.id) }, committed: committed)
            recordExperiences(dropped, dropped: true)
            return dropped.count
        }
    }

    @discardableResult public func clearQueued(id: String, onlyHeld held: String? = nil) throws -> Int {
        try locked { rows, committed in
            guard let i = rows.firstIndex(where: { $0.id == id }) else { return 0 }
            let operation = rows[i].operationID
            let onlyHeld = held != nil
            let withdrawn = Set((rows[i].queued ?? []).filter { held == nil || ($0.id == held && $0.waitingForMac == true) }.map(\.id))
            let count = withdrawn.count
            let reserved = !onlyHeld && rows[i].queueReservation != nil
            if withdrawn.contains(operation), rows[i].sendEvidence["reason"] == .string("mac_busy") {
                rows[i].receipt = .object(["status": .string("cancelled"), "sent": .bool(false), "terminal": .bool(true),
                    "detail": .string("The waiting message was withdrawn. Nothing was sent.")])
                rows[i].stop = .init(outcome: .stopped, operationID: rows[i].operationID, at: Date(),
                    detail: "The waiting message was withdrawn. Nothing was sent.")
                Self.absorbExchange(into: &rows[i])
            }
            if onlyHeld {
                rows[i].queued?.removeAll { withdrawn.contains($0.id) }
                if rows[i].queued?.isEmpty == true { rows[i].queued = nil }
            } else {
                rows[i].queued = nil
                rows[i].queueReservation = nil
            }
            if count > 0 || reserved { rows[i].updatedAt = Date(); try save(rows, committed: committed) }
            return count
        }
    }

    @discardableResult public func update(id: String, operationID: String, touch: Bool = true,
        edit: (inout AgentConversationRecord) throws -> Void) throws -> AgentConversationRecord {
        try locked { rows, committed in
            guard let i = rows.firstIndex(where: { $0.id == id && $0.operationID == operationID }) else {
                throw Failure.movedOn
            }
            let identity = rows[i]
            try edit(&rows[i])
            guard rows[i].id == identity.id, rows[i].agent == identity.agent,
                  rows[i].scopeSessionID == identity.scopeSessionID,
                  rows[i].operationID == operationID else { throw Failure(message: "Conversation identity cannot change.") }
            Self.absorbExchange(into: &rows[i])
            if touch && rows[i] != identity || rows[i].phase != identity.phase || rows[i].exchanges?.last?.replied != identity.exchanges?.last?.replied {
                rows[i].updatedAt = Date()
            }
            if rows[i].selected {
                for j in rows.indices where j != i && rows[j].scopeSessionID == rows[i].scopeSessionID && rows[j].agent == rows[i].agent {
                    rows[j].selected = false
                }
            }
            try save(rows, committed: committed)
            noteReplies(was: identity, now: rows[i], from: rows[i].agent)
            return rows[i]
        }
    }

    public func handle(_ target: AgentConversationLiveTarget, conversationID: String? = nil, messageID: String? = nil,
                       readInput: [String: JSONValue] = [:], sentRow: AgentConversationSentRow? = nil) throws {
        guard let id = target.recordID, let operation = target.operationID else { return }
        try update(id: id, operationID: operation, touch: false) {
            guard $0.phase == "sending" || $0.phase == "waiting" else {
                throw Failure(message: "This send has already ended; its handle was not changed.")
            }
            if let conversationID { $0.conversationID = conversationID }
            if let messageID, let index = $0.exchanges?.lastIndex(where: { $0.id == operation }) {
                $0.exchanges?[index].messageID = messageID
            }
            if let sentRow, let index = $0.exchanges?.lastIndex(where: { $0.id == operation }) {
                $0.exchanges?[index].sentRow = sentRow
            }
            if !readInput.isEmpty {
                $0.readInput = ($0.readInput ?? [:]).merging(readInput) { _, new in new }
            }
        }
    }

    public func moveRoute(from old: AgentPeerContact, to new: AgentPeerContact) throws {
        let was = Self.routeFingerprint(old), now = Self.routeFingerprint(new)
        guard was != now else { return }
        try locked { rows, committed in
            var moved = false
            for i in rows.indices where rows[i].agent == "peer:" + new.id && rows[i].peerRouteFingerprint == was {
                rows[i].peerRouteFingerprint = now
                if rows[i].takenName != true { rows[i].conversationID = nil }
                moved = true
            }
            if moved { try save(rows, committed: committed) }
        }
    }

    public static func routeFingerprint(_ peer: AgentPeerContact) -> String {
        fingerprint(peer)
    }

    static let routeChanged = "The contact's connection changed. Check the saved route before continuing. The existing conversation was preserved."

    public static func sameRoute(_ saved: String?, _ peer: AgentPeerContact?) -> Bool {
        guard let peer else { return saved == nil }
        return saved == routeFingerprint(peer)
    }

    private static func fingerprint(_ peer: AgentPeerContact) -> String {
        let fields = [peer.transport.rawValue, peer.endpoint.absoluteString, peer.acpWorkingDirectory ?? "", "",
                      peer.conversationLabel ?? "", peer.hostWorkspace ?? ""]
        let data = (try? JSONEncoder().encode(fields)) ?? Data()
        return SHA256Hex.of(data)
    }
}

extension AgentConversationStore {
    public static func lastExchanges(peers: [AgentPeerContact], records: [AgentConversationRecord],
                                     dataRoot: URL, tailBytes: Int? = nil) -> [String: (summary: String, count: Int, replyState: JSONValue?)] {
        var found: [String: (summary: String, count: Int, replyState: JSONValue?)] = [:]
        let identity = AgentContactIdentity(contacts: peers)
        let recipes = AgentRecipeStore.snapshot()
        let dot = ChatGPTDotIPCTransport.snapshot(at: dataRoot)
        let transcripts = try? ChatSessionRetention.transcriptFiles(dataRoot: dataRoot,
            archived: tailBytes == nil ? (try ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot)) : [:])
        for peer in peers {
            let lines: [ContactThread.Line]
            do { lines = try ContactThread.mergedTranscript(dataRoot: dataRoot, owner: peer.id, tailBytes: tailBytes, identity: identity, transcripts: transcripts).lines }
            catch {
                found[peer.id] = ("History unavailable: \(error.localizedDescription)", 0, nil)
                continue
            }
            found[peer.id] = lastExchange(in: lines, peer: peer, records: records, recipes: recipes, dot: dot, root: dataRoot)
        }
        return found
    }

    static func lastExchange(in lines: [ContactThread.Line], peer: AgentPeerContact, records: [AgentConversationRecord],
                             recipes: AgentRecipeStore.Snapshot, dot: ChatGPTDotIPCTransport.Snapshot, root: URL)
        -> (summary: String, count: Int, replyState: JSONValue?)? {
        guard let last = lines.last else { return nil }
        let agent = "peer:" + peer.id
        let row = records.lazy.filter { $0.agent == agent }.max { $0.updatedAt < $1.updatedAt }
        let owned = ChatGPTDotIPCTransport.owns(peer, recipes: recipes)
        let receipt = owned
            ? AgentConversationView.dotReply(.object([:]), sentAt: last.mine ? last.at : nil, available: dot.available)
            : row?.phase == "sending" ? nil : row?.receipt
        let standing = owned ? AgentMessageStanding.dot(peer.name, heard: last.sendID != nil, available: dot.available)
            : last.sendID.map { send in
                let kept = AgentMessageStanding.kept(send, in: records)
                let answered = kept.flatMap { $0.exchange.heldAnswerID(in: $0.row, root: root) } != nil
                return AgentMessageStanding.of(send, kept: kept, line: last, contact: peer.name, answered: answered)
            }
        return (summary(last, answering: lines.dropLast().contains(where: \.mine), standing: standing),
                lines.count(where: { !$0.mine }), last.mine ? receipt?.objectValue?["reply_state"] : nil)
    }

    private static func summary(_ last: ContactThread.Line, answering: Bool, standing: AgentMessageStanding?) -> String {
        let when = last.date.map { at in
            let clock = DateFormatter()
            clock.dateFormat = Calendar.current.isDateInToday(at) ? "HH:mm" : "MMM d HH:mm"
            return clock.string(from: at)
        } ?? "at a time its line doesn't keep"
        if !last.mine { return answering ? "last answered \(when)" : "last heard from them \(when)" }
        guard let standing else { return "last message \(when)" }
        return "last message \(when): \(standing.word)" + (standing.why.map { " — " + String($0.prefix(160)) } ?? "")
    }
}
