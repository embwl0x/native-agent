import NativeAgentShared
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `HeldSend.swift` | Held send records, scoped work reads, unanswered questions, withdrawals and delivery of exact answers |

public struct HeldSend: Sendable {
    public struct Line: Codable, Sendable {
        public var event: String
        public var life: String
        public var at: Date
        public var contact: String?
        public var conversation: String?
        public var row: String?
        public var scope: String?
        var reply: String?
        public var name: String?
        public var label: String?
        public var byPerson: Bool?
        var ownWork: Bool?
        public var task: String?
        public var by: String?
        public var from: String?
        public var attribution: MessageAttribution?
        public var text: String?

        init(_ event: String) { self.event = event; life = ExperienceStore.processID; at = Date() }
    }

    public let id: String
    public private(set) var sent: Line?
    public private(set) var answered: Line?
    public private(set) var withdrawn: Line?
    public private(set) var passed: Line?
    public private(set) var delivered: Line?
    public private(set) var offered: Line?
    private(set) var batched: Line?
    public private(set) var outcome: Line?
    public private(set) var unreadable: String?
    public private(set) var missing = false

    fileprivate mutating func withholdWords() {
        sent?.text = nil
        answered?.text = nil
    }

    static let callerEnded = "caller_ended"

    public var owed: Bool { answered == nil && withdrawn == nil }
    public var awaited: Bool { owed && passed == nil }

    func answerID(for contact: String, row: String? = nil) -> String? {
        guard sent?.contact == contact, row == nil || sent?.row == nil || sent?.row == row,
              let from = answered?.from, !from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let id = answered?.by, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }

    init(id: String, data: Data?, path: String) {
        self.id = id
        guard let data else { missing = true; unreadable = "its record \(path) is missing"; return }
        let committed = data.lastIndex(of: 10).map { data[...$0] } ?? Data()
        let decoder = JSONDecoder()
        for (number, bytes) in committed.split(separator: 10).enumerated() {
            guard let line = try? decoder.decode(Line.self, from: Data(bytes)) else {
                (sent, answered, withdrawn, passed, delivered, offered, batched, outcome) = (nil, nil, nil, nil, nil, nil, nil, nil)
                unreadable = "line \(number + 1) of its record \(path) cannot be read"
                return
            }
            switch line.event {
            case "sent": if sent == nil { sent = line }
            case "answered": if owed { answered = line }
            case "withdrawn": if owed { withdrawn = line }
            case "passed": if awaited { passed = line }
            case "delivered": if delivered == nil { delivered = line }
            case "offered": if offered == nil { offered = line }
            case "batched": if batched == nil { batched = line }
            case "outcome": if outcome == nil { outcome = line }
            default: break
            }
        }
        if sent == nil, withdrawn == nil {
            (answered, passed, delivered, offered, batched, outcome) = (nil, nil, nil, nil, nil, nil)
            unreadable = "its record \(path) has no sent line"
        }
    }

    init(id: String, unreadable: String) { self.id = id; self.unreadable = unreadable }
}

public struct HeldSends: Sendable {
    public let folder: URL
    private var archive: URL { folder.appendingPathComponent("archive", isDirectory: true) }
    var dataRoot: URL { folder.deletingLastPathComponent().deletingLastPathComponent() }

    public init(dataRoot: URL) { folder = dataRoot.appendingPathComponent("agents/held", isDirectory: true) }

    func file(_ id: String) -> URL? {
        guard id.utf8.count == 36, UUID(uuidString: id) != nil else { return nil }
        return folder.appendingPathComponent(id.lowercased() + ".jsonl")
    }

    private static let standings = StampedMemo<URL, HeldSend>(capacity: 256)

    func standing(_ id: String) -> HeldSend? {
        guard let url = file(id) else { return nil }
        let path = SnapshotTailOpLog.fileStamp(url) == .absent ? archive.appendingPathComponent(url.lastPathComponent) : url
        return try? Self.standings.value(for: path, stamps: { [SnapshotTailOpLog.fileStamp(path)] }) {
            var record = read(id)
            if let issue = record.unreadable { throw AgentConversationStore.Failure(message: issue) }
            record.withholdWords()
            return record
        }
    }

    public func read(_ id: String) -> HeldSend {
        guard let url = file(id) else { return HeldSend(id: id, data: nil, path: id) }
        do {
            let data: Data
            do { data = try Data(contentsOf: url) }
            catch CocoaError.fileReadNoSuchFile {
                data = try Data(contentsOf: archive.appendingPathComponent(url.lastPathComponent))
            }
            return HeldSend(id: id, data: data, path: url.path)
        }
        catch CocoaError.fileReadNoSuchFile { return HeldSend(id: id, data: nil, path: url.path) }
        catch { return HeldSend(id: id, unreadable: "its record \(url.path) cannot be read: \(error.localizedDescription)") }
    }

    @discardableResult
    func append<T>(_ id: String, _ decide: (HeldSend) throws -> (HeldSend.Line?, T)) throws -> T {
        guard let url = file(id) else { throw AgentConversationStore.Failure(message: "\(id) is not a send id; nothing was recorded.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try CredentialFileLock.withLock(url) {
            let (line, result) = try decide(read(id))
            guard let line else { return result }
            let created = !FileManager.default.fileExists(atPath: url.path)
            if created { FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            let data = try handle.readToEnd() ?? Data()
            let committed = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
            if committed != data.count { try handle.truncate(atOffset: UInt64(committed)) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try handle.seekToEnd()
            try handle.write(contentsOf: try encoder.encode(line) + Data([10]))
            try handle.synchronize()
            if created { try DurableFiles.syncDirectory(folder) }
            return result
        }
    }

    func send(_ row: AgentConversationRecord, conversation: String, task: String?) throws {
        try append(row.operationID) { record in
            guard record.missing else { return (nil, ()) }
            var line = HeldSend.Line("sent")
            let exchange = row.exchanges?.last { $0.id == row.operationID }
            line.contact = row.agent; line.conversation = conversation; line.row = row.id
            line.scope = exchange?.scopeSessionID ?? row.scopeSessionID
            line.reply = Happening.replyAddress(row.replyRoute, surface: row.sourceSurface)
            line.name = row.name; line.label = row.label; line.byPerson = row.personInitiated == true; line.task = task
            line.ownWork = exchange?.ownWork
            line.text = exchange?.prompt
                .map { String(TurnSecretRedactor.redactText($0).prefix(Self.askedLimit)) }
            return (line, ())
        }
    }

    static let askedLimit = 160

    struct Work: Sendable {
        var rows: [HeldSend]
        var unreadable: Int
        var scoped: Bool
    }

    func matching(_ prefix: String) throws -> [HeldSend] {
        let names = try workFiles() + workFiles(in: archive)
        return Set(names.filter { $0.hasPrefix(prefix) }).map { read(String($0.dropLast(6))) }
    }

    func answering(_ id: String) throws -> [HeldSend] {
        let names = try workFiles() + workFiles(in: archive)
        var found: [HeldSend] = []
        for name in Set(names) {
            try Task.checkCancellation()
            let record = read(String(name.dropLast(6)))
            if record.answered?.by == id || record.sent?.task == id { found.append(record) }
        }
        return found
    }

    private func workFiles(in directory: URL? = nil) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: (directory ?? folder).path)
                .filter { $0.hasSuffix(".jsonl") }.sorted()
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    var workPaths: [URL] {
        [folder] + ((try? workFiles()) ?? []).map { folder.appendingPathComponent($0) }
    }

    func question(_ id: String) -> String? {
        let record = read(id)
        return record.awaited && record.sent?.byPerson != true ? asked(record) : nil
    }

    func work(sends: [String]? = nil) throws -> Work {
        let files = try sends?.map { $0 + ".jsonl" } ?? workFiles()
        var result = Work(rows: [], unreadable: 0, scoped: sends != nil)
        for name in files {
            var row = read(String(name.dropLast(6)))
            if row.unreadable != nil { result.unreadable += 1; continue }
            guard row.sent != nil, sends != nil || row.passed == nil || row.answered != nil else { continue }
            row.withholdWords()
            result.rows.append(row)
        }
        return result
    }

    func awaiting(row: String) throws -> [HeldSend] {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        return names.filter { $0.hasSuffix(".jsonl") }.map { read(String($0.dropLast(6))) }
            .filter { $0.awaited && $0.unreadable == nil && $0.sent?.row == row }
            .sorted { ($0.sent?.at ?? .distantPast) < ($1.sent?.at ?? .distantPast) }
    }

    public enum Claim: Sendable, Equatable {
        case answered
        case taken
        case unmatched
    }

    public func claim(_ id: String, contact: String, by: String, text: String, from: String,
                      attribution: MessageAttribution? = nil) throws -> Claim {
        let identity = try AgentContactIdentity(dataRoot: dataRoot)
        let (claim, origin): (Claim, HeldSend.Line?) = try append(id) { record in
            if let why = record.unreadable {
                throw AgentConversationStore.Failure(message: "Held send \(id) is still owed and was not answered: \(why). Repair it, then send again.")
            }
            guard let to = record.sent?.contact, identity.canonical(to) == identity.canonical(contact) else { return (nil, (.unmatched, nil)) }
            if let answered = record.answered { return (nil, (answered.by == by ? .answered : .taken, nil)) }
            if record.withdrawn != nil { return (nil, (.taken, nil)) }
            var line = HeldSend.Line("answered")
            line.by = by; line.from = from; line.text = text
            line.attribution = attribution
            return (line, (.answered, record.sent))
        }
        if let origin {
            if let session = origin.scope {
                AgentMessageStanding.Moved.post(session)
            } else if let rows = try? AgentConversationStore(dataRoot: dataRoot).recordsUnlocked(),
                      let kept = AgentMessageStanding.kept(id, in: rows), kept.row.agent == origin.contact,
                      origin.row == nil || origin.row == kept.row.id {
                AgentMessageStanding.Moved.post(kept.exchange.scopeSessionID ?? kept.row.scopeSessionID)
            }
        }
        if claim == .answered {
            AgentConversationRunning.shared.changed()
            Self.publish(dataRoot: dataRoot)
        }
        return claim
    }

    func withdraw(_ id: String, row: String) async throws -> (changed: Bool, released: Bool, detail: String) {
        let store = AgentConversationStore(dataRoot: dataRoot)
        var released = false
        var detail = "I can’t confirm where it is. I need its held entry or the contact’s receipt. Nothing was withdrawn."
        let withdrew: Bool = try CredentialFileLock.withLock(store.fileURL) {
            guard let saved = try store.loadCommitted().first(where: { $0.id == row }) else { return false }
            let exchange = saved.exchanges?.first { $0.id == id }
            let ended: Bool = try append(id) { record in
                guard record.unreadable == nil, let sent = record.sent, sent.row == row, sent.contact == saved.agent else { return (nil, false) }
                if record.answered != nil || exchange?.replied == true {
                    detail = "\(saved.name) already answered it. Nothing was withdrawn."
                    return (nil, false)
                }
                if record.withdrawn != nil {
                    detail = "It was already withdrawn."
                    return (nil, false)
                }
                if let at = saved.reachedAt(id) {
                    released = true
                    detail = "It arrived at \(NativeTimestampFormat.local(at)). I stopped waiting for an answer. The message stays there."
                } else if saved.acceptedHeldSend(id) {
                    released = true
                    detail = "\(saved.name) already received it. I stopped waiting for an answer. The message stays there."
                } else if exchange?.status == "held" || saved.queueReservation != id && saved.queued?.contains(where: { $0.id == id && $0.waitingForMac == true }) == true {
                    detail = "It was still here. I withdrew it before it went to \(saved.name)."
                } else { return (nil, false) }
                return (HeldSend.Line("withdrawn"), true)
            }
            if ended { try store.retireWithdrawn(id) }
            return ended
        }
        if withdrew {
            do { try await archive(id) }
            catch { nativeLog("Withdrawn held send %@ could not be archived: %@", id, error.localizedDescription) }
            AgentConversationRunning.shared.changed()
        }
        return (withdrew, released, detail)
    }

    public static func answeredNote(_ id: String) -> String {
        "This message is your answer to the held message \(id); it reached its sender. Nothing else ran."
    }


    final class Carries: NativeAgentCore.TurnPart, Sendable {
        static let unset: Carries? = nil
        private struct Slot {
            let owner: Carries
            var open = true
            var sends = Set<String>()
        }
        private static let slots = Mutex([String: Slot]())
        private let reads = Mutex([String: Set<String>]())
        let root: URL
        let turnID: String
        init(turn: inout Turn) {
            root = turn.dataRoot.standardizedFileURL.resolvingSymlinksInPath()
            turnID = turn.id
            turn[Self.self] = self
        }

        func admit(_ id: String) { Self.slots.withLock { $0[id] = Slot(owner: self) } }

        func take(_ send: String, turn: Turn, dataRoot: URL) {
            guard turn.id == turnID, let invocation = turn.invocationID,
                  root.path == dataRoot.standardizedFileURL.resolvingSymlinksInPath().path else { return }
            Self.slots.withLock { slots in
                guard slots[invocation]?.owner === self, slots[invocation]?.open == true else { return }
                slots[invocation]?.sends.insert(send.lowercased())
            }
        }

        func finish(_ invocation: String, result: JSONValue? = nil) {
            let held = Self.slots.withLock { slots in
                slots[invocation]?.open = false
                return slots[invocation]?.sends.isEmpty == false
            }
            let keeping = held ? (result.map(HeldSends.answers(in:)) ?? []).map { $0.lowercased() } : []
            let shown = Set((result.map(HeldSends.wholeAnswers(in:)) ?? []).map { $0.lowercased() })
            if !shown.isEmpty { reads.withLock { $0[invocation, default: []].formUnion(shown) } }
            let publish = Self.slots.withLock { slots in
                guard var slot = slots[invocation] else { return false }
                let released = slot.sends.subtracting(keeping)
                slot.sends.formIntersection(keeping)
                slots[invocation] = slot.sends.isEmpty ? nil : slot
                return released.contains { send in !slots.values.contains { $0.owner.root.path == root.path && $0.sends.contains(send) } }
            }
            if publish { HeldSends.publish(dataRoot: root) }
        }

        func finish() {
            let invocations = Self.slots.withLock { slots in slots.compactMap { $0.value.owner === self ? $0.key : nil } }
            for id in invocations { finish(id) }
        }

        func taken(_ invocation: String) -> Set<String> { reads.withLock { $0.removeValue(forKey: invocation) ?? [] } }

        static func holds(_ id: String, root: String) -> Bool {
            slots.withLock { $0.values.contains { $0.owner.root.path == root && $0.sends.contains(id) } }
        }
    }

    public static func delivered(_ ids: [String], via: String, dataRoot: URL) async {
        await delivered(ids, via: via, dataRoot: dataRoot) { try await ContactThread.attempt($0, dataRoot: dataRoot) }
    }

    private static func delivered(_ ids: [String], via: String, dataRoot: URL,
                                  write: @Sendable (ContactThread.Entry) async throws -> Void) async {
        let sends = HeldSends(dataRoot: dataRoot)
        for id in Set(ids) where sends.file(id) != nil {
            let record = sends.read(id)
            guard record.answered != nil, record.delivered == nil else { continue }
            do {
                try sends.append(id) { now in
                    guard now.delivered == nil else { return (nil, ()) }
                    var line = HeldSend.Line("delivered"); line.by = via
                    return (line, ())
                }
            } catch { nativeLog("Held send %@'s answer was taken in but not recorded delivered: %@", id, error.localizedDescription) }
            do { try await sends.outcome(record, write: write) }
            catch { nativeLog("Held send %@'s answer is delivered; its thread row or settlement waits for the next pass: %@", id, error.localizedDescription) }
        }
    }

    static func received(_ turn: Turn, invocation: String, kept: Bool, session: String, dataRoot: URL) async {
        guard let noted = turn[Carries.self]?.taken(invocation), !noted.isEmpty, kept else { return }
        let sends = HeldSends(dataRoot: dataRoot)
        let asked = noted.filter { sends.read($0).sent?.scope == session }
        guard !asked.isEmpty else { return }
        await delivered(asked.sorted(), via: "tool", dataRoot: dataRoot)
    }

    public static func answers(inNews happenings: [Experience]) -> [String] {
        happenings.compactMap { $0.happening?.once }.filter { $0.hasPrefix("reply:") }.map { String($0.dropFirst(6)) }
    }

    public static func answers(in result: JSONValue) -> [String] {
        switch result {
        case .object(let fields):
            let own = if case .string(let id)? = fields["held_answer"] { [id] } else { [String]() }
            return own + fields.filter { $0.key != "held_answer" }.values.flatMap { answers(in: $0) }
        case .array(let values): return values.flatMap { answers(in: $0) }
        default: return []
        }
    }

    static func wholeAnswers(in result: JSONValue) -> [String] {
        switch result {
        case .object(let fields):
            let whole = fields["answer"] != nil && fields["answer_clipped"] == nil
                || fields["reply"]?.nonblankString != nil && fields["reply_truncated"] != .bool(true)
            let own = if whole, case .string(let id)? = fields["held_answer"] { [id] } else { [String]() }
            return own + fields.values.flatMap { wholeAnswers(in: $0) }
        case .array(let values): return values.flatMap { wholeAnswers(in: $0) }
        default: return []
        }
    }

    private func outcome(_ record: HeldSend, write: @Sendable (ContactThread.Entry) async throws -> Void) async throws {
        if record.outcome != nil { try await archive(record.id); return }
        guard let answer = record.answered, let text = answer.text, let sent = record.sent, let contact = sent.contact,
              contact.hasPrefix("peer:") else { return }
        let owner = String(contact.dropFirst(5)), from = answer.from ?? contact
        let identity = try AgentContactIdentity(dataRoot: dataRoot)
        if try !ContactThread.mergedLines(dataRoot: dataRoot, owner: owner, identity: identity).contains(where: { $0.answers == record.id }) {
            let replyID = "agent-conversation:" + record.id
            let attribution = answer.attribution ?? .reply(from: answer.from, through: owner, conversationID: sent.conversation,
                to: replyID, identity: identity)
            let frame = AgentContacts.savedReply(owner: owner, name: sent.name ?? owner, text: text)
            try await write(.reply(owner: owner, conversation: sent.conversation, frame: frame,
                replyID: replyID, at: answer.at, from: from, steeredBy: [from], attribution: attribution))
        }
        await Self.settle(record.id, dataRoot: dataRoot)
        guard let experience = try await ExperienceStore.at(dataRoot).experience(record.id),
              experience.owes.values.allSatisfy({ $0.phase.isSettled }) else {
            throw AgentConversationStore.Failure(message: "Held send \(record.id)'s experience is not settled; its outcome is still owed.")
        }
        try append(record.id) { current in
            guard current.unreadable == nil else {
                throw AgentConversationStore.Failure(message: "Held send \(record.id)'s record is unreadable; its outcome was not recorded.")
            }
            return (current.outcome == nil ? HeldSend.Line("outcome") : nil, ())
        }
        try await archive(record.id)
    }

    private func archive(_ id: String) async throws {
        guard let url = file(id), FileManager.default.fileExists(atPath: url.path) else { return }
        let current = read(id)
        guard current.unreadable == nil else { return }
        if current.withdrawn != nil {
            await Self.settle(id, dataRoot: dataRoot)
            if let experience = try await ExperienceStore.at(dataRoot).experience(id),
               !experience.owes.values.allSatisfy({ $0.phase.isSettled }) {
                throw AgentConversationStore.Failure(message: "Withdrawn held send \(id)'s experience is not settled.")
            }
        } else {
            guard let delivered = current.delivered, current.outcome != nil else { return }
            if let news = Self.returnHappening(current, asked: nil) {
                let confirmed = try await ContactReturns.shared.confirm(news, dataRoot: dataRoot)
                guard confirmed || delivered.by != "news" else {
                    throw AgentConversationStore.Failure(message: "Held send \(id)'s return evidence is unavailable.")
                }
            }
        }
        try CredentialFileLock.withLock(url) {
            let record = read(id)
            guard record.unreadable == nil, record.withdrawn != nil || (record.delivered != nil && record.outcome != nil),
                  FileManager.default.fileExists(atPath: url.path) else { return }
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.moveItem(at: url, to: archive.appendingPathComponent(url.lastPathComponent))
            try DurableFiles.syncDirectory(archive)
            try DurableFiles.syncDirectory(folder)
        }
    }

    func asked(_ record: HeldSend) -> String? {
        guard let text = record.sent?.text, let send = try? ExperienceStore.at(dataRoot).recordedExperience(record.id),
              send.steeredBy == [] else { return nil }
        return text
    }

    private static func returnHappening(_ record: HeldSend, asked: String?) -> Happening? {
        guard let sent = record.sent, sent.byPerson != true, let contact = sent.contact, contact.hasPrefix("peer:") else { return nil }
        let owner = String(contact.dropFirst(5))
        let asked = asked.map { "\"" + String($0.prefix(80)) + "\"" } ?? "your message"
        var news = Happening(.returned, subject: "conversation:" + (sent.row ?? record.id), door: "contact:" + owner,
            words: (sent.name ?? owner) + " answered " + asked + " in \"" + String((sent.label ?? "").prefix(60)) + "\"",
            once: "reply:" + record.id, route: sent.scope, reply: sent.reply, shows: "Read its answer: " + readCall(record.id, agent: contact),
            cause: record.id)
        news.ownWork = sent.ownWork
        return news
    }

    static func readCall(_ send: String, agent: String) -> String {
        "app {action:\"agent.read\", args:{agent:\"\(agent)\", exchange:\"\(send)\"}}"
    }

    typealias Writer = @Sendable (ContactThread.Entry) async throws -> Void
    private struct Drain { var next: Writer? }
    private static let publication = Mutex([String: Drain]())

    package static func publish(dataRoot: URL) {
        publish(dataRoot: dataRoot) { try await ContactThread.attempt($0, dataRoot: dataRoot) }
    }

    static func publish(dataRoot: URL, write: @escaping @Sendable (ContactThread.Entry) async throws -> Void) {
        let root = dataRoot.standardizedFileURL.resolvingSymlinksInPath()
        guard publication.withLock({ drains in
            if drains[root.path] != nil { drains[root.path]?.next = write; return false }
            drains[root.path] = Drain()
            return true
        }) else { return }
        Task.detached {
            var next: Writer? = write
            while let writer = next {
                await HeldSends(dataRoot: root).publish(write: writer)
                next = publication.withLock { drains in
                    guard let writer = drains[root.path]?.next else { drains[root.path] = nil; return nil }
                    drains[root.path]?.next = nil
                    return writer
                }
            }
        }
    }

    private func publish(write: @Sendable (ContactThread.Entry) async throws -> Void) async {
        await passOver()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let store = AgentConversationStore(dataRoot: dataRoot)
        for name in names where name.hasSuffix(".jsonl") {
            let record = read(String(name.dropLast(6)))
            if record.withdrawn != nil {
                do {
                    try store.retireWithdrawn(record.id)
                    try await archive(record.id)
                } catch { nativeLog("Withdrawn held send %@ could not be archived: %@", record.id, error.localizedDescription) }
                continue
            }
            guard record.answered != nil, let sent = record.sent, let contact = sent.contact, contact.hasPrefix("peer:") else { continue }
            let row = sent.row ?? record.id
            do { try await outcome(record, write: write) }
            catch { nativeLog("Held send %@'s outcome is still owed; its news is not held for it: %@", record.id, error.localizedDescription) }
            do {
                if record.delivered != nil { continue }
                if sent.byPerson == true { await Self.delivered([record.id], via: "person", dataRoot: dataRoot, write: write); continue }
                if AgentConversationRunning.shared.watched(row),
                   try store.records(reconcilingApprovals: false).first(where: { $0.id == row })?.operationID == record.id { continue }
                guard !Carries.holds(record.id, root: dataRoot.path) else { continue }
                let latest = read(record.id)
                guard latest.answered != nil, latest.delivered == nil,
                      let news = Self.returnHappening(latest, asked: asked(latest)) else { continue }
                guard await ContactReturns.shared.post(news, dataRoot: dataRoot) else {
                    throw AgentConversationStore.Failure(message: "its return publication or repair settlement is still owed")
                }
            } catch {
                nativeLog("Held send %@'s delivery is still owed; the next claim, wait, wake or launch revisits it: %@", record.id,
                    error.localizedDescription)
            }
        }
    }

    static func settle(_ id: String, dataRoot: URL) async {
        await ExperienceStore.record(dataRoot, "agent-conversations") { store in
            if let experience = try await store.experience(id) { try await Self.settle(experience, in: store, dataRoot: dataRoot) }
        }.value
    }

    static func settle(_ experience: Experience, in store: ExperienceStore, dataRoot: URL) async throws {
        let record = HeldSends(dataRoot: dataRoot).read(experience.id)
        guard !record.awaited else { return }
        let changes: [ExperienceStore.Change] = experience.owes.compactMap { key, obligation in
            guard !obligation.phase.isSettled else { return nil }
            return record.answered != nil ? .obligation(key: key, phase: .accepted, evidence: evidence(experience.id))
                : .letGo(key: key, reason: record.withdrawn != nil ? .cancelled : record.passed?.by == HeldSend.callerEnded ? .abandoned : .replaced)
        }
        if !changes.isEmpty { try await store.append(changes, to: experience.id) }
    }

    static func evidence(_ id: String) -> Experience.Ref { .init(source: "agents/held", id: id) }
}

extension AgentConversationStore {
    public var held: HeldSends { HeldSends(dataRoot: fileURL.deletingLastPathComponent().deletingLastPathComponent()) }
}
