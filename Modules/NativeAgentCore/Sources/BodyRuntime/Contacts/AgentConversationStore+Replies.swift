import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
import SenseCore
import os
import CryptoKit
// Blueprint: | `AgentConversationStore+Replies.swift` | Locked replies, ordered pickup, inline delivery and exact acceptance receipts for changed or owed sends |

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
        guard row.agent.hasPrefix("peer:") else { return }
        let receipt: [String: JSONValue] = if case .object(let fields)? = row.receipt { fields } else { [:] }
        guard receipt["retention_error"] == nil else { return }
        let earlier = Dictionary((before.exchanges ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        for exchange in row.exchanges ?? [] {
            guard let reply = exchange.reply, let at = exchange.settledAt,
                  earlier[exchange.id].map({ $0.reply == nil || $0.settledAt == nil }) ?? true,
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
                    let entry = ContactThread.Entry.reply(owner: owner, conversation: row.conversationID, name: row.name,
                        text: source.0, replyID: replyID, at: at, from: from, steeredBy: steeredBy, attribution: evidence)
                    Self.retainReplyWrite { await ContactThread.write(entry, dataRoot: root) }
                }
            }
            let current = exchange.id == row.operationID
            guard wake, exchange.byPerson != true, !current || row.personInitiated != true,
                  !current || row.shownInline != row.operationID + ":" + row.phase,
                  !(current && AgentConversationRunning.shared.watched(row.id)) else { continue }
            Self.returnNews(row, scope: Self.askedIn(exchange.id, row: row, dataRoot: root), once: "reply:" + exchange.id,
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
    package static func returnNews(_ row: AgentConversationRecord, scope: String, once: String, words: String,
                                   dataRoot: URL, deliveryReceipt: Bool = false) -> Task<Void, Never> {
        let happening = returnHappening(row, scope: scope, once: once, words: words)
        return retainReplyWrite { _ = await ContactReturns.shared.post(happening, dataRoot: dataRoot, deliveryReceipt: deliveryReceipt) }
    }

    private static func returnHappening(_ row: AgentConversationRecord, scope: String, once: String, words: String) -> Happening {
        let door = row.agent.hasPrefix("peer:") ? "contact:" + String(row.agent.dropFirst(5)) : row.agent
        return Happening(.returned, subject: "conversation:" + row.id, door: door, words: words, once: once, route: scope)
    }

    static func noteHeldDeliveries(_ rows: [AgentConversationRecord], sends: Set<String>?, dataRoot: URL) async {
        guard sends?.isEmpty != true else { return }
        for row in rows where row.agent.hasPrefix("peer:") {
            let accepted = row.heldAcceptance
            for (send, obligations) in row.settledObligations ?? [:] where sends?.contains(send) != false && obligations["accept"] == accepted {
                let once = deliveredOnce + send
                let news = returnHappening(row, scope: askedIn(send, row: row, dataRoot: dataRoot), once: once,
                    words: row.name + " has your note")
                do {
                    if try await ContactReturns.shared.confirm(news, dataRoot: dataRoot, deliveryReceipt: true) { continue }
                    let messages = try ContactThread.lines(dataRoot: dataRoot, owner: String(row.agent.dropFirst(5)))
                        .filter { $0.sendID == send && $0.mine }
                    guard messages.count == 1, let message = messages.first else {
                        throw Failure(message: "Delivered message \(send) has no unique canonical send row; restore its contact transcript.")
                    }
                    guard !message.byPerson else { continue }
                    await retainReplyWrite { _ = await ContactReturns.shared.post(news, dataRoot: dataRoot, deliveryReceipt: true) }.value
                } catch {
                    await ContactReturns.oweDelivery(news, dataRoot: dataRoot, error: error)
                }
            }
        }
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
            try Self.absorbExchange(into: &rows[i], file: fileURL)
            try save(rows, committed: committed)
            noteReplies(was: before, now: rows[i], wake: false, from: rows[i].agent)
            return true
        }
    }

    public func offerBridgeReplyToInlineWait(agent: String, messageID: String, answerID: String, text: String,
                                             from: String, steeredBy: [String], attribution: MessageAttribution? = nil) throws -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let identity = try AgentContactIdentity(dataRoot: fileURL.deletingLastPathComponent().deletingLastPathComponent())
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
            try answer(&rows[index], id: answerID, text: text, from: from, steeredBy: steeredBy)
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
        guard let held, held != caller, let owner = ContactCaller(conversation: held, peer: peerID) else { return true }
        return try !named && !owner.isLive()
    }

    public func holdReply(peer: AgentPeerContact, session: String, sendID: String, text: String) throws {
        guard session.hasPrefix(ContactThread.prefix(owner: peer.id)), UUID(uuidString: sendID) != nil else {
            throw Failure(message: "The held answer does not name this contact's conversation and send identity.")
        }
        try Self.validateHeldText(text)
        try locked { rows, committed in
            let agent = "peer:" + peer.id
            let existing = rows.filter { (($0.exchanges ?? []) + ($0.releasing ?? [])).contains { $0.id == sendID } }
            if !existing.isEmpty {
                guard existing.count == 1, existing[0].agent == agent else {
                    throw Failure(message: "The held answer's exchange identity is ambiguous; repair its saved record.")
                }
                return
            }
            let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
            let messages = try ContactThread.lines(dataRoot: root, owner: peer.id).filter { $0.sendID == sendID && $0.mine }
            guard messages.count == 1, let message = messages.first, try Self.heldText(message) == text else {
                throw Failure(message: "The held answer has no unique matching contact send row; repair its transcript.")
            }
            if message.sendState != nil { return }
            let conversation = Self.heldThread(session: session, peerID: peer.id)
            guard rows.count < 512 else { throw Failure(message: "The saved conversation limit has been reached; the answer stays saved.") }
            var row = AgentConversationRecord(id: sendID, scopeSessionID: session, agent: agent, name: peer.name,
                label: Self.heldName(conversation, agent: agent, contact: peer.name, in: rows), conversationID: conversation, phase: "ready",
                operationID: sendID, updatedAt: message.at,
                sourceSurface: "agent-bridge", operationStartedAt: message.at, expectsReply: false)
            let life = try DataRootLife.current(in: root)
            var exchange = AgentConversationExchange.started(operationID: sendID, at: message.at, message: text)
            exchange.scopeSessionID = session
            exchange.lifeID = life
            exchange.phase = "ready"; exchange.status = "held"; exchange.expectsReply = false
            row.exchanges = try AgentConversationExchange.bounded([exchange], file: fileURL)
            row.updatedAt = Date()
            row.lifeID = life
            row.peerRouteFingerprint = Self.routeFingerprint(peer)
            row.receipt = .object(["status": .string("held"), "conversation_id": .string(conversation),
                "detail": .string("Held for \(peer.name): it goes out in the result of \(peer.name)'s next call. Do not resend.")])
            rows.append(row)
            try save(rows, committed: committed)
        }
    }

    package static func validateHeldText(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure(message: "The answer has no words or files to hold; nothing was held.")
        }
        guard text.utf8.count <= AgentConversationExchange.textLimit else {
            throw Failure(message: "Nothing was held: a contact's held message keeps at most \(AgentConversationExchange.textLimit / 1024) KiB. "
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
            let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
            func owe(_ row: AgentConversationRecord, _ exchange: AgentConversationExchange, _ error: Error) {
                RepairOwed.owe(root, id: exchange.id, kind: .message,
                    evidence: [.init(source: "agents/conversations", id: row.id)],
                    operation: "agent.held.drain:" + exchange.id, owner: fileURL.path,
                    words: "Held message \(exchange.id) remains undelivered: " + error.localizedDescription,
                    lever: "Repair this send's named payload, caller evidence or response capacity; do not resend it.")
            }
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
                    for exchange in row.exchanges ?? [] where waiting(exchange) && self.held.read(exchange.id).owed { owe(row, exchange, error) }
                    return false
                }
            }
            guard !pending.isEmpty else { return ([], 0) }
            let lines = try ContactThread.lines(dataRoot: root, owner: String(agent.dropFirst(5)))
            var remaining = 0
            let all = pending.flatMap { row in
                (row.exchanges ?? []).compactMap { exchange -> Held? in
                    guard waiting(exchange) else { return nil }
                    let record = self.held.read(exchange.id)
                    guard record.owed else { return nil }
                    remaining += 1
                    do {
                        let expects = exchange.expectsReply ?? (row.operationID == exchange.id ? row.expectsReply : nil)
                        if let damage = record.unreadable, !record.missing || expects == true {
                            throw Failure(message: "Held message \(exchange.id) needs repair: " + damage)
                        }
                        if let sent = record.sent, sent.contact != agent || sent.row != row.id {
                            throw Failure(message: "The answer record for \(exchange.id) belongs to a different contact or conversation.")
                        }
                        let messages = lines.filter { $0.sendID == exchange.id && $0.mine }
                        guard messages.count == 1, let message = messages.first else {
                            throw Failure(message: "Held message \(exchange.id) has no unique canonical payload; repair its contact transcript.")
                        }
                        let replyTo = expects != false && record.sent != nil ? exchange.id : nil
                        return Held(row: row.id, exchange: exchange.id, at: exchange.sentAt,
                            text: try Self.heldText(message), conversation: row.conversationID, name: row.label, replyTo: replyTo)
                    } catch {
                        owe(row, exchange, error)
                        return nil
                    }
                }
            }.sorted { $0.at < $1.at }
            var taken: [Held] = []
            for item in all {
                guard fits([item]) else {
                    if let row = pending.first(where: { $0.id == item.row }),
                       let exchange = row.exchanges?.first(where: { $0.id == item.exchange }) {
                        owe(row, exchange, Failure(message: "The full message exceeds this host's response capacity."))
                    }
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
            for item in taken {
                RepairOwed.settle(root, operation: "agent.held.drain:" + item.exchange,
                    evidence: .init(source: "agents/conversations", id: item.row))
            }
            return (taken, remaining - taken.count)
        }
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
        let dataRoot = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        let file = fileURL
        let settle: @Sendable (Bool) -> Void = { written in
            do { try AgentConversationStore(dataRoot: dataRoot).settleHeld(taken, written: written, to: name, via: door) }
            catch {
                let words = "Held message settlement failed: " + error.localizedDescription
                    + "; response written: \(written); exchanges: " + taken.map(\.exchange).joined(separator: ", ")
                RepairOwed.owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .message, operation: "agent.held.settle:" + peer, owner: file.path,
                    words: words, lever: "Repair the saved delivery transition against its original response outcome before any resend.",
                    nextCall: ToolFailureError.call("app", ["action": .string("agent.read"), "args": .object(["agent": .string("peer:" + peer)])]))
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
                          let exchange = ((rows[i].exchanges ?? []) + (rows[i].releasing ?? [])).first(where: { $0.id == item.exchange }),
                          exchange.status == "delivered" || exchange.reply != nil else { continue }
                    let accepted = rows[i].heldAcceptance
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
        let identity = try AgentContactIdentity(dataRoot: fileURL.deletingLastPathComponent().deletingLastPathComponent())
        return try locked { rows, committed in
            guard !messageID.isEmpty, let index = rows.firstIndex(where: {
                identity.canonical($0.agent) == identity.canonical(agent) && $0.phase == "waiting" && $0.readInput?["message_id"] == .string(messageID)
            }) else { return false }
            let before = rows[index]
            try answer(&rows[index], id: answerID, text: text, from: from, steeredBy: steeredBy)
            try save(rows, committed: committed)
            let reader = identity.owners(String(rows[index].agent.dropFirst(5))).map { ContactThread.prefix(owner: $0) }
            if !(landedIn.map { session in reader.contains { session.hasPrefix($0) } } ?? false) {
                noteReplies(was: before, now: rows[index], wake: false, from: from, steeredBy: steeredBy,
                            answer: (rows[index].operationID, text, from), attribution: attribution)
            }
            return true
        }
    }

    func answer(_ row: inout AgentConversationRecord, id: String, text: String, from: String, steeredBy: [String]) throws {
        var receipt: [String: JSONValue] = if case .object(let fields)? = row.receipt { fields } else { [:] }
        receipt["reply"] = .string(text)
        receipt["reply_evidence_id"] = .string(id)
        receipt["status"] = .string("answered")
        receipt["reply_from"] = .string(from)
        receipt["reply_steered_by"] = .array(steeredBy.map(JSONValue.string))
        row.receipt = Self.cacheReceipt(.object(receipt))
        row.phase = "ready"
        row.automaticRead = false; row.nextReadAt = nil
        row.updatedAt = Date()
        try Self.absorbExchange(into: &row, file: fileURL)
    }

    @discardableResult public func noteDelegationEvent(agent: String, messageIDs: [String],
                                                     notice: (AgentConversationRecord) -> AgentConversationNotice?) throws -> Int {
        try locked { rows, _ in
            var changed = 0
            for index in rows.indices {
                let row = rows[index]
                guard row.agent == agent, case .string(let messageID)? = row.readInput?["message_id"],
                      messageIDs.contains(messageID) else { continue }
                let next = ["waiting", "attention", "ready"].contains(row.phase) && row.personInitiated != true ? notice(row) : nil
                guard row.notice != next, next == nil || row.notice?.event != next?.event else { continue }
                rows[index].notice = next
                changed += 1
            }
            if changed > 0 { try save(rows, committed: loadCommitted()) }
            return changed
        }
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
        let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        let owner = String(row.agent.dropFirst(5)), id = exchange ?? row.operationID
        let identity = try AgentContactIdentity(dataRoot: root)
        func savedReply() throws -> ContactThread.Line? {
            try ContactThread.mergedLines(dataRoot: root, owner: owner, identity: identity)
                .last(where: { $0.answers == id && ContactThread.bridgedText($0.text) == ContactThread.bridgedText(text) })
        }
        var line = try savedReply()
        if line == nil {
            let from: String = if case .string(let source)? = fields["reply_from"] { source } else { row.agent }
            let steering: [String] = if case .array(let values)? = fields["reply_steered_by"] {
                values.compactMap { if case .string(let peer) = $0 { peer } else { nil } }
            } else { [] }
            let replyID = "agent-conversation:" + id
            let attribution = MessageAttribution.reply(from: fields["reply_from"]?.stringValue, through: owner,
                conversationID: row.exchanges?.last { $0.id == id }?.protocolConversationID ?? outcome.conversationID,
                to: replyID, identity: identity)
            let entry = ContactThread.Entry.reply(owner: owner, conversation: row.conversationID, name: row.name, text: text,
                replyID: replyID, at: Date(), from: from, steeredBy: steering, attribution: attribution)
            try await Task.detached { try await ContactThread.attempt(entry, dataRoot: root) }.value
            line = try savedReply()
        }
        guard let line else {
            throw Failure(message: "The contact's answer was written but its conversation row could not be located.")
        }
        fields["reply_location"] = .object(["tool": .string("app"), "input": .object([
            "action": .string("agent.read"), "args": .object(["agent": .string(row.agent),
                "conversation": .string(row.id), "history_exchange": .string(line.id)])])])
        return .object(fields)
    }

    public static func cacheReceipt(_ value: JSONValue) -> JSONValue {
        if let data = try? JSONEncoder().encode(value), data.count <= 96 * 1024 { return value }
        guard case .object(let root) = value else { return value }
        func excerpt(_ fields: [String: JSONValue], textLimit: Int, remaining: inout Int) -> [String: JSONValue] {
            var result: [String: JSONValue] = ["receipt_truncated": .bool(true)]
            for key in ["status", "run_status", "state", "conversation_id", "conversationId", "thread_id", "task_id",
                        "message_id", "messageId", "matched_message_id", "entry_id", "completed", "terminal", "sent",
                        "accepted", "read", "needs_input", "needs_authentication", "reply_state", "reason", "error",
                        "execution_error", "detail", "untrusted_remote_data", "background_send", "delivery", "reply_observation",
                        "reply_from", "reply_evidence_id", "replied_at", "ended_at", "approvalId", "filePath", "effects", "agent", "transport", "retention_error"] {
                guard var field = fields[key] else { continue }
                if ["detail", "error", "execution_error", "retention_error"].contains(key), case .string(let text) = field {
                    field = .string(AgentConversationExchange.clipped(text, limit: min(2048, textLimit)).text)
                }
                if let bytes = try? JSONEncoder().encode(field), bytes.count <= remaining {
                    result[key] = field; remaining -= bytes.count
                } else {
                    var omitted: [JSONValue] = if case .array(let values)? = result["omitted_fields"] { values } else { [] }
                    omitted.append(.string(key)); result["omitted_fields"] = .array(omitted)
                }
            }
            for key in ["reply_location", "read_with", "reply_steered_by", "recipient_evidence"] {
                if let locator = fields[key], let bytes = try? JSONEncoder().encode(locator), bytes.count <= 8192 { result[key] = locator }
            }
            let answer = AgentConversationExchange.answer(fields)
            if let text = answer.text {
                let clipped = AgentConversationExchange.clipped(text, limit: textLimit)
                result["reply"] = .string(clipped.text)
                result["reply_truncated"] = .bool(clipped.truncated || answer.truncated)
            }
            return result
        }
        var limit = AgentConversationExchange.textLimit
        while true {
            var remaining = 40 * 1024
            let result = excerpt(root, textLimit: limit, remaining: &remaining)
            let receipt = JSONValue.object(result)
            if limit == 0 || ((try? JSONEncoder().encode(receipt).count) ?? 0) <= 96 * 1024 { return receipt }
            limit /= 2
        }
    }

    static func absorbExchange(into row: inout AgentConversationRecord, file: URL) throws {
        guard row.phase != "sending", var history = row.exchanges,
              let index = history.firstIndex(where: { $0.id == row.operationID }) else { return }
        history[index].absorb(row)
        row.exchanges = try AgentConversationExchange.bounded(history, file: file)
    }
}
