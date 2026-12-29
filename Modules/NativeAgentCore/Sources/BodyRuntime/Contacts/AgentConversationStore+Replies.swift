import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
import SenseCore
// Blueprint: | `AgentConversationStore+Replies.swift` | Locked replies, ordered pickup, inline delivery and exact acceptance receipts for changed sends |

extension AgentConversationStore {
    private static let pendingReplyWrites = WorkDrain()

    @discardableResult
    private static func retainReplyWrite(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        pendingReplyWrites.launch(work)
    }

    static func joinPendingReplyWrites() async {
        await pendingReplyWrites.drain()
    }

    public static let heldReplySurface = "agent-held"

    func noteReplies(was before: AgentConversationRecord, now row: AgentConversationRecord, wake: Bool = true,
                     from: String, steeredBy: [String] = [], answer: (id: String, text: String, respondent: String?)? = nil,
                     attribution: MessageAttribution? = nil, retained: String? = nil) {
        guard row.agent.hasPrefix("peer:"), row.exchanges != before.exchanges else { return }
        let receipt = row.sendEvidence
        guard receipt["retention_error"] == nil else { return }
        let earlier = Set((before.exchanges ?? []).lazy.filter { $0.replied && $0.settledAt != nil }.map(\.id))
        for exchange in row.exchanges ?? [] {
            guard let reply = exchange.reply, let at = exchange.settledAt, !earlier.contains(exchange.id),
                  exchange.id != row.operationID || (row.deliveryState != "delivering" && row.deliveryRunID == nil) else { continue }
            if exchange.id != retained, exchange.id != row.operationID || receipt["reply_location"] == nil {
                let original = exchange.id == row.operationID ? AgentConversationExchange.answer(receipt) : (text: nil, truncated: false)
                let source: (String, Bool)
                if let answer, answer.id == exchange.id { source = (answer.text, false) }
                else { source = (original.text ?? reply, original.text == nil ? exchange.replyTruncated : original.truncated) }
                if !source.1 {
                    let owner = String(row.agent.dropFirst(5)), replyID = "agent-conversation:" + exchange.id
                    let respondent = exchange.id == row.operationID ? receipt["reply_from"]?.stringValue : nil
                    let exact = answer?.id == exchange.id
                    let evidence = (exact ? attribution : nil) ?? .reply(from: exact ? answer?.respondent : respondent,
                        through: owner, conversationID: exchange.protocolConversationID ?? row.conversationID,
                        to: replyID, identity: try? AgentContactIdentity(dataRoot: root))
                    let frame = AgentContacts.savedReply(owner: owner, name: row.name, text: source.0)
                    let entry = ContactThread.Entry.reply(owner: owner, conversation: row.conversationID, frame: frame,
                        replyID: replyID, at: at, from: from, steeredBy: steeredBy, attribution: evidence)
                    Self.retainReplyWrite { await ContactThread.write(entry, dataRoot: root) }
                }
            }
            let current = exchange.id == row.operationID
            guard wake, exchange.byPerson != true, !current || row.personInitiated != true,
                  !current || row.shownInline != row.operationID + ":" + row.phase,
                  !(current && AgentConversationRunning.shared.watched(row.id)) else { continue }
            Self.returnNews(row, scope: Self.askedIn(exchange.id, row: row, dataRoot: root), once: "reply:" + exchange.id, answering: exchange.id,
                words: row.name + " replied in \"" + String(row.label.prefix(60)) + "\"", dataRoot: root)
        }
    }

    static func askedIn(_ send: String, row: AgentConversationRecord, dataRoot: URL) -> String {
        row.exchanges?.last(where: { $0.id == send })?.scopeSessionID ?? HeldSends(dataRoot: dataRoot).read(send).sent?.scope ?? row.scopeSessionID
    }

    static let deliveredOnce = "delivered:"

    static let notSentOnce = "not-sent:"

    static func isDeliveryReceipt(_ happening: Happening) -> Bool {
        happening.kind == .returned && happening.once.hasPrefix(deliveredOnce)
    }

    static func carriesNoReply(_ happening: Happening) -> Bool {
        isDeliveryReceipt(happening) || happening.kind == .returned && happening.once.hasPrefix(notSentOnce)
    }

    @discardableResult
    package static func returnNews(_ row: AgentConversationRecord, scope: String, once: String, answering send: String, words: String,
                                   dataRoot: URL, deliveryReceipt: Bool = false) -> Task<Void, Never> {
        var news = returnHappening(row, scope: scope, once: once, answering: send, words: words)
        if !deliveryReceipt {
            if let queued = row.queued?.first(where: { $0.id == send }) {
                news.reply = Happening.replyAddress(queued.address?.replyRoute.stringFields, surface: "")
            } else if row.operationID == send, row.scopeSessionID == scope {
                news.reply = Happening.replyAddress(row.replyRoute, surface: row.sourceSurface)
            } else { news.reply = HeldSends(dataRoot: dataRoot).read(send).sent?.reply }
        }
        let happening = news
        return retainReplyWrite { _ = await ContactReturns.shared.post(happening, dataRoot: dataRoot, deliveryReceipt: deliveryReceipt) }
    }

    private static func returnHappening(_ row: AgentConversationRecord, scope: String, once: String, answering send: String, words: String) -> Happening {
        let door = row.agent.hasPrefix("peer:") ? "contact:" + String(row.agent.dropFirst(5)) : row.agent
        var news = Happening(.returned, subject: "conversation:" + row.id, door: door, words: words, once: once, route: scope, cause: send)
        news.ownWork = row.exchanges?.last { $0.id == send }?.ownWork
        return news
    }

    static func noteHeldDeliveries(_ rows: [AgentConversationRecord], sends: Set<String>?, in store: ExperienceStore, dataRoot: URL) async throws -> Bool {
        guard sends?.isEmpty != true else { return true }
        let told = try await store.recorded(rows.flatMap { row in (row.settledObligations ?? [:]).keys.filter { sends?.contains($0) != false }.map { Happening.id(once: deliveredOnce + $0) } })
        var published = true
        for row in rows where row.agent.hasPrefix("peer:") {
            let accepted = row.heldAcceptance
            for (send, obligations) in row.settledObligations ?? [:] where sends?.contains(send) != false && obligations["accept"] == accepted
                && !told.contains(Happening.id(once: deliveredOnce + send)) {
                let exchange = row.exchanges?.last { $0.id == send }
                guard (exchange?.byPerson ?? HeldSends(dataRoot: dataRoot).read(send).sent?.byPerson) != true else { continue }
                let news = returnHappening(row, scope: askedIn(send, row: row, dataRoot: dataRoot), once: deliveredOnce + send, answering: send,
                    words: row.name + " has your note")
                if await !ContactReturns.shared.post(news, dataRoot: dataRoot, deliveryReceipt: true) { published = false }
            }
        }
        return published
    }

    package func offerReplyToInlineWait(_ row: AgentConversationRecord, receipt: JSONValue) throws -> Bool {
        try locked { rows, committed in
            guard let i = rows.firstIndex(where: { $0.id == row.id && $0.operationID == row.operationID }) else { return false }
            let shownInline = rows[i].shownInline
            if shownInline == row.operationID + ":ready"
                || (rows[i].peerRefused && shownInline == row.operationID + ":attention") { return true }
            guard AgentConversationRunning.shared.watched(row.id) else { return false }
            let before = rows[i]
            AgentConversationSession.absorb(receipt, into: &rows[i])
            guard rows[i].phase != "waiting" else { return false }
            rows[i].automaticRead = false; rows[i].nextReadAt = nil; rows[i].deliveryState = nil
            rows[i].updatedAt = Date()
            Self.absorbExchange(into: &rows[i])
            try save(rows, committed: committed)
            noteReplies(was: before, now: rows[i], wake: false, from: rows[i].agent)
            return true
        }
    }

    public func offerBridgeReplyToInlineWait(agent: String, messageID: String, answerID: String, text: String,
                                             from: String, steeredBy: [String], attribution: MessageAttribution? = nil) throws -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let identity = try AgentContactIdentity(dataRoot: root)
        return try locked { rows, committed in
            let matches = rows.indices.filter {
                identity.canonical(rows[$0].agent) == identity.canonical(agent) && rows[$0].readInput?["message_id"] == .string(messageID)
            }
            guard matches.count == 1, let index = matches.first else { return false }
            let before = rows[index]
            let receipt: [String: JSONValue] = if case .object(let fields)? = before.receipt { fields } else { [:] }
            if before.shownInline == before.operationID + ":ready",
               AgentConversationExchange.answer(receipt).text == text {
                return true
            }
            guard AgentConversationRunning.shared.watched(before.id),
                  before.phase == "waiting" else { return false }
            answer(&rows[index], id: answerID, text: text, from: from, steeredBy: steeredBy)
            rows[index].shownInline = before.operationID + ":ready"
            rows[index].deliveryState = nil
            try save(rows, committed: committed)
            noteReplies(was: before, now: rows[index], wake: false, from: from,
                        steeredBy: steeredBy, answer: (before.operationID, text, from), attribution: attribution)
            return true
        }
    }

    public static func heldThread(peerID: String) -> String { ContactCaller.shared(peer: peerID) }

    static func heldThread(session: String, peerID: String) -> String {
        ownThread(scope: session, agent: "peer:" + peerID) ?? heldThread(peerID: peerID)
    }

    static func reaches(_ held: String?, named: Bool, caller: String, peerID: String) throws -> Bool {
        guard let held, held != caller, held != ContactCaller.shared(peer: peerID) else { return true }
        guard let owner = ContactCaller(conversation: held, peer: peerID) else { return !named && !BridgeCore.validMCPSession(held) }
        return try !named && !owner.isLive()
    }

    public func holdReply(peer: AgentPeerContact, session: String, sendID: String, text: String) throws {
        guard session.hasPrefix(ContactThread.prefix(owner: peer.id)), UUID(uuidString: sendID) != nil else {
            throw Failure(message: "The held answer does not name this contact's conversation and send identity.")
        }
        try Self.validateHeldText(text)
        try locked { rows, committed in
            let agent = "peer:" + peer.id
            let existing = rows.filter { $0.exchanges?.contains { $0.id == sendID } == true }
            if !existing.isEmpty {
                guard existing.count == 1, existing[0].agent == agent else {
                    throw Failure(message: "The held answer's exchange identity is ambiguous; repair its saved record.")
                }
                return
            }
            let messages = try ContactThread.lines(dataRoot: root, owner: peer.id).filter { $0.sendID == sendID && $0.mine }
            guard messages.count == 1, let message = messages.first, try Self.heldText(message) == text else {
                throw Failure(message: "The held answer has no unique matching contact send row; repair its transcript.")
            }
            if message.sendState != nil { return }
            guard let at = message.date else {
                throw Failure(message: "The held answer's contact send row has no readable time; repair its transcript.")
            }
            let conversation = Self.heldThread(session: session, peerID: peer.id)
            var row = AgentConversationRecord(id: sendID, scopeSessionID: session, agent: agent, name: peer.name,
                label: Self.heldName(conversation, agent: agent, contact: peer.name, in: rows), conversationID: conversation, phase: "ready",
                operationID: sendID, updatedAt: at,
                sourceSurface: "agent-bridge", operationStartedAt: at, expectsReply: false)
            row.takenName = Self.takenName(conversation, agent: agent, in: rows) == nil ? nil : true
            let life = try DataRootLife.current(in: root)
            var exchange = AgentConversationExchange.started(operationID: sendID, at: at, message: text)
            exchange.scopeSessionID = session
            exchange.lifeID = life
            exchange.phase = "ready"; exchange.status = "held"; exchange.expectsReply = false
            row.exchanges = [exchange]
            row.updatedAt = Date()
            row.lifeID = life
            row.peerRouteFingerprint = Self.routeFingerprint(peer)
            row.receipt = .object(["status": .string("held"), "conversation_id": .string(conversation),
                "detail": .string("Held for \(peer.name): it goes out in the result of \(peer.name)'s next call. Do not resend.")])
            rows.append(row)
            try save(rows, committed: committed)
        }
    }

    package static let heldTextLimit = 8 * 1024

    package static func validateHeldText(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure(message: "The answer has no words or files to hold; nothing was held.")
        }
        guard text.utf8.count <= heldTextLimit else {
            throw Failure(message: "Nothing was held: a contact's held message keeps at most \(heldTextLimit / 1024) KiB. "
                + "The answer was not truncated.")
        }
    }

    package static func heldText(_ message: ContactThread.Line) throws -> String {
        var text = message.text
        if let boundary = message.metadata["workingCommentaryChars"] {
            guard case .int(let cut) = boundary, let count = Int(exactly: cut), count >= 0, count <= text.count else {
                throw Failure(message: "The held answer's commentary boundary is unreadable; repair its saved row.")
            }
            text = String(text.dropFirst(count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var paths: [String] = []
        if let value = message.metadata["attachments"] {
            guard case .array(let files) = value else { throw Failure(message: "The held answer's saved attachments are unreadable.") }
            paths = try files.map { file in
                guard case .object(let fields) = file, let path = fields["path"]?.stringValue, !path.isEmpty else {
                    throw Failure(message: "A held answer attachment has no saved file reference; restore it before delivery.")
                }
                return path
            }
        }
        return heldText(text, filePaths: paths)
    }

    package static func heldText(_ text: String, filePaths: [String]) -> String {
        filePaths.isEmpty ? text : text + "\n\nFiles:\n" + filePaths.joined(separator: "\n")
    }

    public struct Held: Sendable {
        public let row: String
        public let exchange: String
        public let at: Date
        public let text: String
        public let conversation: String?
        public let name: String
        public let replyTo: String?
    }

    static let heldDeliveryUnknown = "uncertain"

    static func retainsHeldDelivery(_ status: String) -> Bool {
        status == "held" || status == "delivering" || status == heldDeliveryUnknown
    }

    func retireWithdrawn(_ send: String) throws {
        try locked { rows, committed in
            var changed = false
            for i in rows.indices {
                for j in rows[i].exchanges?.indices ?? 0..<0 where rows[i].exchanges?[j].id == send && rows[i].exchanges?[j].status == "held" {
                    rows[i].exchanges?[j].status = "cancelled"
                    rows[i].exchanges?[j].left = false
                    rows[i].exchanges?[j].why = "The held message was withdrawn before its contact took it."
                    if rows[i].operationID == send, case .object(var receipt)? = rows[i].receipt {
                        receipt["status"] = .string("cancelled"); receipt["sent"] = .bool(false); receipt["terminal"] = .bool(true)
                        receipt["detail"] = .string("The held message was withdrawn before its contact took it. Nothing was sent.")
                        rows[i].receipt = .object(receipt)
                    }
                    rows[i].updatedAt = Date()
                    changed = true
                }
            }
            if changed { try save(rows, committed: committed) }
        }
    }

    public func takeHeld(agent: String, caller: String, fits: ([Held]) -> Bool) throws -> (taken: [Held], remaining: Int) {
        try locked { rows, committed in
            let epoch = AbandonedTurnReconciler.processEpoch
            var reconciled = false
            for i in rows.indices where rows[i].agent == agent {
                for j in rows[i].exchanges?.indices ?? 0..<0 {
                    guard let exchange = rows[i].exchanges?[j], Self.retainsHeldDelivery(exchange.status),
                          exchange.status != "delivering" || (exchange.settledAt ?? .distantPast) < epoch else { continue }
                    guard agent.hasPrefix("peer:") else { throw Failure(message: "A held send requires its exact contact identity.") }
                    guard exchange.status != "held" else { continue }
                    let record = self.held.read(exchange.id)
                    let status: String
                    if record.sent?.row == rows[i].id, record.answerID(for: agent) != nil { status = "delivered" }
                    else if exchange.status == "delivering" { status = Self.heldDeliveryUnknown }
                    else { continue }
                    rows[i].exchanges?[j].status = status
                    if rows[i].operationID == exchange.id, case .object(var receipt)? = rows[i].receipt {
                        let unknown = status == Self.heldDeliveryUnknown
                        receipt["status"] = .string(status)
                        receipt["delivery"] = .string(unknown ? "unconfirmed" : "delivered")
                        receipt["delivered"] = unknown ? nil : .bool(true)
                        receipt["accepted"] = unknown ? nil : .bool(true)
                        receipt["detail"] = .string(unknown
                            ? "Delivery is uncertain after restart."
                            : "A saved answer confirms delivery.")
                        rows[i].receipt = .object(receipt)
                    }
                    reconciled = true
                }
            }
            if reconciled { try save(rows, committed: committed) }

            func waiting(_ exchange: AgentConversationExchange) -> Bool { exchange.status == "held" }
            let held = rows.filter { $0.agent == agent && ($0.exchanges ?? []).contains(where: waiting) }
            guard !held.isEmpty else { return ([], 0) }
            let writing = Set(rows.filter { row in
                row.agent == agent && row.exchanges?.contains(where: { $0.status == "delivering" }) == true
            }.map { $0.conversationID ?? "" })
            var reached: [String: Bool] = [:]
            let pending = held.filter { row in
                let key = row.conversationID ?? ""
                guard !writing.contains(key) else { return false }
                if let known = reached[key] { return known }
                do {
                    let found = try Self.reaches(row.conversationID, named: Self.takenName(row.conversationID, agent: agent, in: rows) != nil,
                        caller: caller, peerID: String(agent.dropFirst(5)))
                    reached[key] = found
                    return found
                } catch {
                    nativeLog("Held messages in %@ wait: %@", row.id, error.localizedDescription)
                    return false
                }
            }
            guard !pending.isEmpty else { return ([], 0) }
            let sends = Set(pending.flatMap { row in (row.exchanges ?? []).filter(waiting).map(\.id) })
            let lines = try ContactThread.lines(dataRoot: root, owner: String(agent.dropFirst(5)), reaching: sends)
            var remaining = 0
            let all = pending.flatMap { row in
                (row.exchanges ?? []).compactMap { exchange -> Held? in
                    guard waiting(exchange) else { return nil }
                    let record = self.held.read(exchange.id)
                    guard record.owed else { return nil }
                    remaining += 1
                    do { return try Self.heldItem(exchange, in: row, record: record, lines: lines) }
                    catch {
                        nativeLog("Held message %@ waits: %@", exchange.id, error.localizedDescription)
                        return nil
                    }
                }
            }.sorted { $0.at < $1.at }
            var taken: [Held] = []
            for item in all {
                guard fits([item]) else {
                    nativeLog("Held message %@ waits: it is larger than one response to this host.", item.exchange)
                    continue
                }
                guard fits(taken + [item]) else { break }
                taken.append(item)
            }
            guard !taken.isEmpty else { return ([], remaining) }
            Self.mark(taken, in: &rows, from: { $0.status == "held" }) { exchange, receipt in
                exchange.status = "delivering"
                exchange.settledAt = Date()
                receipt?["status"] = .string("delivering")
            }
            try save(rows, committed: loadCommitted())
            return (taken, remaining - taken.count)
        }
    }

    static func heldItem(_ exchange: AgentConversationExchange, in row: AgentConversationRecord, record: HeldSend,
                         lines: [ContactThread.Line]) throws -> Held {
        let expects = exchange.expectsReply ?? (row.operationID == exchange.id ? row.expectsReply : nil)
        if let damage = record.unreadable, !record.missing {
            throw Failure(message: "Held message \(exchange.id) needs repair: " + damage)
        }
        if let sent = record.sent, sent.contact != row.agent || sent.row != row.id {
            throw Failure(message: "The answer record for \(exchange.id) belongs to a different contact or conversation.")
        }
        guard let message = lines.last(where: { $0.sendID == exchange.id && $0.mine }) else {
            throw Failure(message: "Held message \(exchange.id) is not in its contact's saved conversation.")
        }
        return Held(row: row.id, exchange: exchange.id, at: exchange.sentAt, text: try heldText(message), conversation: row.conversationID,
                    name: row.label, replyTo: expects != false && record.sent != nil ? exchange.id : nil)
    }

    public struct HeldDrain: Sendable {
        public let taken: [Held]
        public let remaining: Int
        public let settle: @Sendable (_ written: Bool) -> Void
        public static let nothing = HeldDrain(taken: [], remaining: 0, settle: { _ in })
    }

    public func drainHeld(peer: String, conversation: String, name: String, via door: String, fits: ([Held]) -> Bool) throws -> HeldDrain {
        let held = try takeHeld(agent: "peer:" + peer, caller: conversation, fits: fits)
        guard !held.taken.isEmpty else { return HeldDrain(taken: [], remaining: held.remaining, settle: { _ in }) }
        let taken = held.taken
        let dataRoot = root
        let settle: @Sendable (Bool) -> Void = { written in
            do { try AgentConversationStore(dataRoot: dataRoot).settleHeld(taken, written: written, to: name, via: door) }
            catch {
                nativeLog("Held messages %@ stay in delivery, written: %@: %@", taken.map(\.exchange).joined(separator: ", "),
                    String(written), error.localizedDescription)
            }
        }
        return HeldDrain(taken: taken, remaining: held.remaining, settle: settle)
    }

    public func settleHeld(_ taken: [Held], written: Bool, to name: String, via tool: String) throws {
        guard !taken.isEmpty else { return }
        let now = Date()
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        try locked { rows, committed in
            var changed = Self.mark(taken, in: &rows, from: { $0.status == "delivering" }) { exchange, receipt in
                exchange.status = written ? "delivered" : "held"
                exchange.settledAt = written ? now : nil
                receipt?["status"] = .string(exchange.status)
                guard written else { return }
                exchange.deliveredAt = now
                receipt?["delivered"] = .bool(true)
                receipt?["delivery"] = .string("delivered")
                receipt?["accepted"] = .bool(true)
                receipt?["detail"] = .string(
                    "Delivered to \(name) at \(clock.string(from: now)), in the result of its \(tool) call.")
            }
            if written {
                for item in taken {
                    guard let i = rows.firstIndex(where: { $0.id == item.row }),
                          let exchange = rows[i].exchanges?.first(where: { $0.id == item.exchange }),
                          exchange.status == "delivered" || exchange.replied else { continue }
                    let accepted = rows[i].heldAcceptance
                    if rows[i].heldDeliveredAt?[item.exchange] == nil {
                        rows[i].heldDeliveredAt = rows[i].heldDeliveredAt ?? [:]
                        rows[i].heldDeliveredAt?[item.exchange] = exchange.deliveredAt ?? now
                        changed = true
                    }
                    if rows[i].settledObligations?[item.exchange]?["accept"] == accepted { continue }
                    rows[i].settledObligations = rows[i].settledObligations ?? [:]
                    rows[i].settledObligations?[item.exchange, default: [:]]["accept"] = accepted
                    changed = true
                }
            }
            guard changed else { return }
            try save(rows, committed: committed)
        }
    }

    @discardableResult
    private static func mark(_ items: [Held], in rows: inout [AgentConversationRecord],
                             from: (AgentConversationExchange) -> Bool,
                             _ edit: (inout AgentConversationExchange, inout [String: JSONValue]?) -> Void) -> Bool {
        var edited = false
        for item in items {
            guard let i = rows.firstIndex(where: { $0.id == item.row }),
                  let j = rows[i].exchanges?.firstIndex(where: { $0.id == item.exchange }),
                  let exchange = rows[i].exchanges?[j], from(exchange) else { continue }
            var changed = exchange
            var receipt: [String: JSONValue]? = nil
            if rows[i].operationID == item.exchange, case .object(let fields)? = rows[i].receipt { receipt = fields }
            edit(&changed, &receipt)
            rows[i].exchanges?[j] = changed
            if let receipt { rows[i].receipt = .object(receipt) }
            rows[i].updatedAt = Date()
            edited = true
        }
        return edited
    }

    @discardableResult public func settleReply(agent: String, messageID: String, answerID: String, text: String,
                                               landedIn: String? = nil, from: String, steeredBy: [String], attribution: MessageAttribution? = nil) throws -> Bool {
        let identity = try AgentContactIdentity(dataRoot: root)
        return try locked { rows, committed in
            guard !messageID.isEmpty, let index = rows.firstIndex(where: {
                identity.canonical($0.agent) == identity.canonical(agent) && $0.phase == "waiting" && $0.readInput?["message_id"] == .string(messageID)
            }) else { return false }
            let before = rows[index]
            answer(&rows[index], id: answerID, text: text, from: from, steeredBy: steeredBy)
            let landed = landedIn.map { session in
                identity.owners(String(rows[index].agent.dropFirst(5))).contains { session.hasPrefix(ContactThread.prefix(owner: $0)) }
            } ?? false
            if landed, let j = rows[index].exchanges?.firstIndex(where: { $0.id == rows[index].operationID }) { rows[index].exchanges?[j].words = .look }
            try save(rows, committed: committed)
            if !landed {
                noteReplies(was: before, now: rows[index], wake: false, from: from, steeredBy: steeredBy,
                            answer: (rows[index].operationID, text, from), attribution: attribution)
            }
            return true
        }
    }

    func answer(_ row: inout AgentConversationRecord, id: String, text: String, from: String, steeredBy: [String]) {
        var receipt: [String: JSONValue] = if case .object(let fields)? = row.receipt { fields } else { [:] }
        receipt["reply"] = .string(text)
        receipt["reply_evidence_id"] = .string(id)
        receipt["status"] = .string("answered")
        receipt["reply_from"] = .string(from)
        receipt["reply_steered_by"] = .array(steeredBy.map(JSONValue.string))
        row.receipt = .object(receipt)
        row.phase = "ready"
        row.automaticRead = false; row.nextReadAt = nil
        row.updatedAt = Date()
        Self.absorbExchange(into: &row)
    }

    package func retainReply(_ receipt: JSONValue, for row: AgentConversationRecord,
                             exchange: String? = nil) async throws -> JSONValue {
        guard row.agent.hasPrefix("peer:"), case .object(var fields) = receipt,
              fields["reply_location"] == nil else { return receipt }
        let answer = AgentConversationExchange.answer(fields)
        guard let text = answer.text, !answer.truncated else { return receipt }
        var outcome = row
        AgentConversationSession.absorb(receipt, into: &outcome)
        guard outcome.phase != "waiting", outcome.phase != "sending" else { return receipt }
        let owner = String(row.agent.dropFirst(5)), id = exchange ?? row.operationID
        let identity = try AgentContactIdentity(dataRoot: root)
        let frame = AgentContacts.savedReply(owner: owner, name: row.name, text: text)
        func savedReply() throws -> ContactThread.Line? {
            try ContactThread.mergedLines(dataRoot: root, owner: owner, identity: identity)
                .last(where: { $0.answers == id && !$0.mine && $0.speech == frame.body })
        }
        var line = try savedReply()
        if line == nil {
            let entry = Self.reply(frame, to: id, in: row, receipt: fields, conversation: outcome.conversationID, at: Date(), identity: identity)
            try await Task.detached { try await ContactThread.attempt(entry, dataRoot: root) }.value
            line = try savedReply()
        }
        guard let line else {
            throw Failure(message: "The contact's answer was written but its conversation row could not be located.")
        }
        fields["reply_location"] = .object(["tool": .string("app"), "input": .object([
            "action": .string("agent.read"), "args": .object(["agent": .string(row.agent),
                "conversation": .string(row.id), "cursor": .string(line.id), "limit": .int(1)])])])
        return .object(fields)
    }

    static func absorbExchange(into row: inout AgentConversationRecord) {
        guard row.phase != "sending", let index = row.exchanges?.firstIndex(where: { $0.id == row.operationID }) else { return }
        var exchange = row.exchanges![index]
        exchange.absorb(row)
        row.exchanges![index] = exchange
    }
}
