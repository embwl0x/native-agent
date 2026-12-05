import NativeAgentShared
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `HeldSend.swift` | `HeldSend`, `HeldSends`: one append-only record per held send (agents/held/<send>.jsonl); only its answer or the agent's withdrawal ends it |

/// A held send: the agent's message to a contact that collects its messages, owed that contact's answer. Its record is one file of lines, each
/// appended once and never rewritten, each saying the process life that wrote it: `sent`, then at most one of `answered` (the first wins) or
/// `withdrawn` (the agent's own), `delivered` once a turn takes the answer in, and `outcome` once its thread row and settlement land.
/// Nothing else ends what the send is owed: not another send, not a
/// restart, not a missing or unreadable file, which reads as still owed and says why.
public struct HeldSend: Sendable {
    public struct Line: Codable, Sendable {
        public var event: String
        public var life: String
        public var at: Date
        public var contact: String?
        public var conversation: String?
        public var row: String?
        public var scope: String?
        public var name: String?
        public var label: String?
        public var byPerson: Bool?
        public var task: String?
        // answered: the message that is the answer (its own id), who said it, and its words. delivered: what carried it into the turn's input,
        // `tool` (a tool result) or `news` (its return news).
        public var by: String?
        public var from: String?
        public var text: String?

        init(_ event: String) { self.event = event; life = ExperienceStore.processID; at = Date() }
    }

    public let id: String
    public private(set) var sent: Line?
    public private(set) var answered: Line?
    public private(set) var withdrawn: Line?
    public private(set) var delivered: Line?
    public private(set) var outcome: Line?
    public private(set) var unreadable: String?
    public private(set) var missing = false

    public var owed: Bool { answered == nil && withdrawn == nil }

    init(id: String, data: Data?, path: String) {
        self.id = id
        guard let data else { missing = true; unreadable = "its record \(path) is missing"; return }
        // A last line with no newline is an append that never finished: it was never part of the record.
        let committed = data.lastIndex(of: 10).map { data[...$0] } ?? Data()
        let decoder = JSONDecoder()
        for (number, bytes) in committed.split(separator: 10).enumerated() {
            guard let line = try? decoder.decode(Line.self, from: Data(bytes)) else {
                (sent, answered, withdrawn, delivered, outcome) = (nil, nil, nil, nil, nil)
                unreadable = "line \(number + 1) of its record \(path) cannot be read"
                return
            }
            switch line.event {
            case "sent": if sent == nil { sent = line }
            case "answered": if owed { answered = line }
            case "withdrawn": if owed { withdrawn = line }
            case "delivered": if delivered == nil { delivered = line }
            case "outcome": if outcome == nil { outcome = line }
            default: break
            }
        }
        // A withdrawal needs no sent line: the agent can let go of a send whose record was lost.
        if sent == nil, withdrawn == nil {
            (answered, delivered, outcome) = (nil, nil, nil)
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

    /// A send's file; nil for anything but a send id, so an id from outside never names another path.
    func file(_ id: String) -> URL? {
        guard id.utf8.count == 36, UUID(uuidString: id) != nil else { return nil }
        return folder.appendingPathComponent(id.lowercased() + ".jsonl")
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
            // Cut only an append that never finished, so this line starts a line of its own.
            let committed = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
            if committed != data.count { try handle.truncate(atOffset: UInt64(committed)) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try handle.seekToEnd()
            try handle.write(contentsOf: try encoder.encode(line) + Data([10]))
            try handle.synchronize()
            if created { try SwiftNativePersistenceCore.syncDirectory(folder) }
            return result
        }
    }

    func send(_ row: AgentConversationRecord, conversation: String, task: String?) throws {
        try append(row.operationID) { record in
            guard record.missing else { return (nil, ()) }
            var line = HeldSend.Line("sent")
            line.contact = row.agent; line.conversation = conversation; line.row = row.id; line.scope = row.scopeSessionID
            line.name = row.name; line.label = row.label; line.byPerson = row.personInitiated == true; line.task = task
            return (line, ())
        }
    }

    public enum Claim: Sendable, Equatable {
        case answered
        case taken
        case unmatched
    }

    /// A contact's message naming a held send (`id`, its reply_to) is its answer, once: the first `answered` line wins. `by` is the message's own
    /// id. A record that is missing or cannot be read refuses the claim: the send stays owed, and the message is not taken as ordinary work.
    public func claim(_ id: String, contact: String, by: String, text: String, from: String) throws -> Claim {
        let identity = try AgentContactIdentity(dataRoot: dataRoot)
        let claim: Claim = try append(id) { record in
            if let why = record.unreadable {
                throw AgentConversationStore.Failure(message: "Held send \(id) is still owed and was not answered: \(why). Repair it, then send again.")
            }
            guard let to = record.sent?.contact, identity.canonical(to) == identity.canonical(contact) else { return (nil, .unmatched) }
            if let answered = record.answered { return (nil, answered.by == by ? .answered : .taken) }
            if record.withdrawn != nil { return (nil, .taken) }
            var line = HeldSend.Line("answered")
            line.by = by; line.from = from; line.text = text
            return (line, .answered)
        }
        if claim == .answered {
            AgentConversationRunning.shared.changed()
            Self.publish(dataRoot: dataRoot)
        }
        return claim
    }

    /// The agent's own withdrawal: the send is owed nothing more, and its experience settles in the same step an answer's does. Only a send still
    /// owed is withdrawn; every delivery reads the record and skips it.
    func withdraw(_ id: String) async throws -> Bool {
        let withdrew: Bool = try append(id) { record in
            guard record.unreadable == nil || record.missing, record.owed else { return (nil, false) }
            return (HeldSend.Line("withdrawn"), true)
        }
        if withdrew {
            await Self.settle(id, dataRoot: dataRoot)
            AgentConversationRunning.shared.changed()
        }
        return withdrew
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
            // The turn took the answer in: that fact is recorded first, whatever its thread row and settlement do after.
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

    /// The answer's thread row and settled experience, receipted once. An unreceipted pass writes only a missing reply or unsettled obligations.
    private func outcome(_ record: HeldSend, write: @Sendable (ContactThread.Entry) async throws -> Void) async throws {
        if record.outcome != nil { try archive(record.id); return }
        guard let answer = record.answered, let text = answer.text, let sent = record.sent, let contact = sent.contact,
              contact.hasPrefix("peer:") else { return }
        let owner = String(contact.dropFirst(5)), from = answer.from ?? contact
        let identity = try AgentContactIdentity(dataRoot: dataRoot)
        if try !ContactThread.mergedLines(dataRoot: dataRoot, owner: owner, identity: identity).contains(where: { $0.answers == record.id }) {
            try await write(.reply(owner: owner, conversation: sent.conversation, name: sent.name ?? owner, text: text,
                replyID: "agent-conversation:" + record.id, at: answer.at, from: from, steeredBy: [from]))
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
        try archive(record.id)
    }

    /// Move only records proving both delivery and outcome; addressed reads retain the same record and send lock.
    private func archive(_ id: String) throws {
        guard let url = file(id) else { return }
        try CredentialFileLock.withLock(url) {
            let record = read(id)
            guard record.unreadable == nil, record.delivered != nil, record.outcome != nil,
                  FileManager.default.fileExists(atPath: url.path) else { return }
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.moveItem(at: url, to: archive.appendingPathComponent(url.lastPathComponent))
            try SwiftNativePersistenceCore.syncDirectory(archive)
            try SwiftNativePersistenceCore.syncDirectory(folder)
        }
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

    /// Every answered, undelivered record gets its outcome and its news, keyed by its send id (`reply:<send>`): a news already recorded is the
    /// same news, still owed to the agent until a turn takes it in. No news while a wait watches the send or carries its answer to a turn: that wait
    /// delivers it, and publication runs again when the wait ends.
    private func publish(write: @Sendable (ContactThread.Entry) async throws -> Void) async {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let store = AgentConversationStore(dataRoot: dataRoot)
        for name in names where name.hasSuffix(".jsonl") {
            let record = read(String(name.dropLast(6)))
            guard record.answered != nil, let sent = record.sent, let contact = sent.contact, contact.hasPrefix("peer:") else { continue }
            let owner = String(contact.dropFirst(5)), row = sent.row ?? record.id, once = "reply:" + record.id
            // The outcome receipt is bookkeeping: an owed outcome never withholds the answer's news.
            do { try await outcome(record, write: write) }
            catch { nativeLog("Held send %@'s outcome is still owed; its news is not held for it: %@", record.id, error.localizedDescription) }
            do {
                if record.delivered != nil { continue }
                // The user's own send's answer is theirs, in its thread: it reaches them there.
                if sent.byPerson == true { await Self.delivered([record.id], via: "person", dataRoot: dataRoot, write: write); continue }
                if AgentConversationRunning.shared.watched(row),
                   try store.records(reconcilingApprovals: false).first(where: { $0.id == row })?.operationID == record.id { continue }
                guard !Carries.holds(record.id, root: dataRoot.path) else { continue }
                let latest = read(record.id)
                guard latest.answered != nil, latest.delivered == nil else { continue }
                await ContactReturns.shared.post(Happening(.returned, subject: "conversation:" + row, door: "contact:" + owner,
                    words: (sent.name ?? owner) + " replied in \"" + String((sent.label ?? "").prefix(60)) + "\"", once: once,
                    route: sent.scope), dataRoot: dataRoot)
                guard try await ExperienceStore.at(dataRoot).experience("happening:" + once) != nil else {
                    throw AgentConversationStore.Failure(message: "its news was not recorded")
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

    /// A held send's experience moves only by its record: answered accepts it, withdrawn lets it go, anything else leaves it owed.
    static func settle(_ experience: Experience, in store: ExperienceStore, dataRoot: URL) async throws {
        let record = HeldSends(dataRoot: dataRoot).read(experience.id)
        guard !record.owed else { return }
        let changes: [ExperienceStore.Change] = experience.owes.compactMap { key, obligation in
            guard !obligation.phase.isSettled else { return nil }
            return record.answered != nil ? .obligation(key: key, phase: .accepted, evidence: evidence(experience.id))
                : .letGo(key: key, reason: .cancelled)
        }
        if !changes.isEmpty { try await store.append(changes, to: experience.id) }
    }

    static func evidence(_ id: String) -> Experience.Ref { .init(source: "agents/held", id: id) }
}

extension AgentConversationStore {
    public var held: HeldSends { HeldSends(dataRoot: fileURL.deletingLastPathComponent().deletingLastPathComponent()) }
}
