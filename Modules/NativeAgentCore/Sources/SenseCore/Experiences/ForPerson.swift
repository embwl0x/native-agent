import NativeAgentShared
import Synchronization
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ForPerson.swift` | Delivery queue, acceptance and destination-bound settlement |

/// What is for the user, held in memory: every experience addressed to `person` that is open or settled in the last 30 days (newest 500).
/// Loaded once from the record; its own writes feed it before they return, and other owners' writes reach it through the store's write stream.
public actor ForPerson {
    public enum Reading: String, Sendable { case unread, read, archived, dismissed }
    public enum PutAway: String, Sendable { case archived, dismissed, resolved }
    public enum Filed: Sendable, Equatable { case born, refreshed, unchanged, settled }

    public struct Attempt: Sendable, Equatable {
        public let matter: String
        public let door: Door
        public let id: String
    }

    public static let person = "person"
    public struct DidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = ForPerson
        public init() {}
    }
    static let horizon: TimeInterval = 30 * 24 * 60 * 60
    static let bound = 500
    private static let owners = Mutex([URL: ForPerson]())

    public static func at(_ root: URL) -> ForPerson {
        let key = root.standardizedFileURL
        return owners.withLock { owners in
            if let owner = owners[key] { return owner }
            let owner = ForPerson(root: key)
            owners[key] = owner
            return owner
        }
    }

    public nonisolated let root: URL
    private var reading: [String: Experience] = [:]
    /// The phone's canonical event id for each matter in the reading, so a receipt finds its matter without a query.
    private var byPhoneEvent: [String: String] = [:]
    private var loaded: Task<Result<Void, Error>, Never>?
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]

    private init(root: URL) { self.root = root }


    public func matters() async throws -> [Experience] {
        try await load()
        return reading.values.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }

    public func matter(_ id: String) async throws -> Experience? {
        try await load()
        return reading[id]
    }

    /// The 64-hex id the phone carries for a matter (its alerts, receipts and actions only accept canonical ids).
    public nonisolated static func phoneEvent(_ id: String) -> String {
        NativeAgentDeviceEventIdentity.notification(userInfo: ["itemId": id])
    }

    public func matter(phoneEvent event: String) async throws -> Experience? {
        try await load()
        return byPhoneEvent[event.lowercased()].flatMap { reading[$0] }
    }

    /// The inbox wire, the same for the Mac and the phone's `inbox.json`. The inbox is a reading, never a copy of a conversation: a matter is a row
    /// when it asks the user, when something went wrong, or when it has no thread; words or a done whose thread is a conversation live there (its doors
    /// still reach the user's phone).
    public func inbox() async throws -> [InboxItemRecord] {
        try await matters().filter { Self.isRow($0) }.compactMap(Self.card)
    }

    public static func isRow(_ matter: Experience) -> Bool {
        matter.owes["decide"] != nil || matter.face?.row?.tone == .failed || thread(matter) == nil
    }

    public static func thread(_ matter: Experience) -> Door? {
        let doors = matter.owes.values.compactMap { Door(address: $0.to) }.filter { $0 != .phone && $0 != .mac }
        if let door = doors.sorted(by: { $0.address < $1.address }).first { return door }
        guard let open = matter.face?.row?.open, open.hasPrefix("chat:") else { return nil }
        return .conversation(String(open.dropFirst(5)))
    }

    public func changes() -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = continuation
            continuation.yield(())
            continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        }
    }

    /// Deliveries the router still owes, oldest first (a conversation's door is its owner's); `retrying` adds the ones a door refused.
    public func owed(retrying: Bool = false) async throws -> [(matter: Experience, door: Door)] {
        try await matters().reversed().flatMap { matter in
            matter.owes.compactMap { key, owed -> (matter: Experience, door: Door)? in
                // A retry also takes a reservation whose send never started (a quit between reserve and send), so it is sent, not stranded.
                guard key.hasPrefix("deliver:"), owed.phase == .owed || retrying && (owed.phase == .rejected || owed.phase == .reserved),
                      let door = Door(address: owed.to), door.surface != "conversation" else { return nil }
                return (matter, door)
            }
        }
    }

    public static func reading(_ matter: Experience) -> Reading {
        if let outcome = matter.outcome {
            return outcome.domain == person && outcome.status == Reading.dismissed.rawValue ? .dismissed : .archived
        }
        if matter.owes["decide"]?.phase.isSettled == true { return .archived }
        return matter.progress == Reading.read.rawValue ? .read : .unread
    }


    /// Births the matter with its doors (fixed at birth), or refreshes the face of the one already told. A matter the user or its owner settled is not
    /// told again: a new happening mints a new id.
    @discardableResult
    public func tell(_ matter: Matter, doors: [Door], steeredBy: [String] = ["unrecorded"]) async throws -> Filed {
        if let open = matter.open, !PartFace.isLink(open) {
            throw ToolFailureError("A matter's row leads only to a face link (chat:, page:, approval:, card:, dream:, url:https://, url:http://); "
                + "\(open) is none.",
                                   effects: .none, owner: "experiences:" + matter.id)
        }
        try await load()
        let filed = Mutex(Filed.unchanged)
        try await write(matter.id) { store in
            guard let current = try await store.experience(matter.id) else {
                try await store.begin(matter.born(doors: doors, steeredBy: steeredBy))
                filed.withLock { $0 = .born }
                return
            }
            guard Self.reading(current) != .archived, Self.reading(current) != .dismissed else { filed.withLock { $0 = .settled }; return }
            let face = matter.face(at: current.face?.row?.at ?? current.at)
            guard current.face != face else { return }
            try await store.append([.face(face)], to: matter.id)
            filed.withLock { $0 = .refreshed }
        }
        return filed.withLock { $0 }
    }


    /// An owner's later outcome revises the existing face, including history, without reopening consent or owing a second delivery.
    @discardableResult
    public func updateFace(_ matter: Matter) async throws -> Filed {
        try await load()
        let filed = Mutex(Filed.unchanged)
        try await write(matter.id) { store in
            guard let current = try await store.experience(matter.id) else {
                throw ToolFailureError("The matter to update does not exist.", effects: .none, owner: matter.id)
            }
            let face = matter.face(at: current.face?.row?.at ?? current.at)
            guard face != current.face else { return }
            try await store.append([.face(face)], to: matter.id)
            filed.withLock { $0 = .refreshed }
        }
        return filed.withLock { $0 }
    }

    public func read(_ id: String) async throws {
        try await write(id) { store in
            guard let current = try await store.experience(id), Self.reading(current) == .unread else { return }
            try await store.append([.progress(Reading.read.rawValue)], to: id)
        }
    }

    public func putAway(_ id: String, _ how: PutAway) async throws {
        try await write(id) { store in
            guard let current = try await store.experience(id), current.outcome == nil else { return }
            let domain = how == .resolved ? current.face?.from ?? Self.person : Self.person
            let outcome = Experience.Outcome(domain: domain, status: how.rawValue, at: NativeTimestampFormat.fractionalZulu(Date()))
            let ask: [ExperienceStore.Change] = current.owes["decide"]?.phase.isSettled == false ? [.letGo(key: "decide", reason: .cancelled)] : []
            // A send already in flight settles from its own transport result or receipt; only deliveries not yet started are let go.
            let unstarted = Self.unsettledDeliveries(current).filter { current.owes[$0]?.phase != .dispatchStarted }
            try await store.append([.outcome(outcome)] + ask + unstarted.map { .letGo(key: $0, reason: .cancelled) }, to: id)
        }
    }

    /// The ask's own owner saw it answered where it lives (the Desk, its card), or gave it up; the doors still owed let it go with it.
    public func answered(_ id: String, evidence: Experience.Ref?, letGo reason: ObligationPhase.LetGo = .abandoned) async throws {
        try await write(id) { store in
            guard let current = try await store.experience(id), current.owes["decide"]?.phase.isSettled == false else { return }
            let settle: ExperienceStore.Change = evidence.map { .obligation(key: "decide", phase: .accepted, evidence: $0) }
                ?? .letGo(key: "decide", reason: reason)
            try await store.append([settle] + Self.unsettledDeliveries(current).map { .letGo(key: $0, reason: .cancelled) }, to: id)
        }
    }


    /// Durable before the transport runs: a door owed or refused is reserved under a new attempt, unless the matter is already answered or put away.
    public func reserve(_ id: String, _ door: Door) async throws -> Attempt? {
        let attempt = Attempt(matter: id, door: door, id: UUID().uuidString.lowercased())
        let won = Atomic(false)
        try await write(id) { store in
            guard let current = try await store.experience(id), current.outcome == nil, current.owes["decide"]?.phase.isSettled != true,
                  // A reservation whose send never started (a quit between reserve and send) is reserved again, never stranded; a started send waits for evidence.
                  let owed = current.owes[door.key], owed.phase == .owed || owed.phase == .rejected || owed.phase == .reserved else { return }
            try await store.append([.obligation(key: door.key, phase: .reserved, attempt: attempt.id)], to: id)
            won.store(true, ordering: .releasing)
        }
        return won.load(ordering: .acquiring) ? attempt : nil
    }

    public func started(_ attempt: Attempt) async throws {
        try await write(attempt.matter) { store in
            try await store.append([.obligation(key: attempt.door.key, phase: .dispatchStarted, attempt: attempt.id)], to: attempt.matter)
        }
    }

    /// The transport's verdict: accepted, rejected or outcome_unknown. A receipt that landed first already settled it.
    public func finished(_ attempt: Attempt, _ phase: ObligationPhase) async throws {
        try await write(attempt.matter) { store in
            guard let owed = try await store.experience(attempt.matter)?.owes[attempt.door.key], !owed.phase.isSettled,
                  owed.attempt == attempt.id else { return }
            try await store.append([.obligation(key: attempt.door.key, phase: phase, attempt: attempt.id)], to: attempt.matter)
        }
    }

    public func accepted(_ id: String, _ door: Door, evidence: Experience.Ref) async throws {
        try await write(id) { store in
            guard let owed = try await store.experience(id)?.owes[door.key], !owed.phase.isSettled else { return }
            try await store.append([.obligation(key: door.key, phase: .accepted, attempt: owed.attempt, evidence: evidence)], to: id)
        }
    }

    public func letGo(_ id: String, _ door: Door, _ reason: ObligationPhase.LetGo) async throws {
        try await write(id) { store in
            guard try await store.experience(id)?.owes[door.key] != nil else { return }
            try await store.append([.letGo(key: door.key, reason: reason)], to: id)
        }
    }


    /// One record read on first use; the write stream, opened before that read so no write falls between them, keeps it after that.
    private func load() async throws {
        if loaded == nil {
            let store = ExperienceStore.at(root)
            loaded = Task {
                let written = await store.written(addressedTo: Self.person)
                do {
                    let recent = try await store.addressed(to: Self.person, after: Date().addingTimeInterval(-Self.horizon), limit: Self.bound)
                    for matter in try await recent + store.open(addressedTo: Self.person) { feed(matter) }
                } catch { return .failure(error) }
                Task { for await matter in written { await self.feed(matter) } }
                return .success(())
            }
        }
        guard let loaded else { return }
        if case .failure(let error) = await loaded.value {
            self.loaded = nil
            throw error
        }
    }

    /// An answer anywhere closes it everywhere: once the user's `decide` settles, the doors still owed let it go.
    private func feed(_ matter: Experience) {
        // Newer is the later committed event, not the later wall clock: a clock moved backward never hides a committed change.
        if let held = reading[matter.id] {
            if let heldSequence = held.sequence, let sequence = matter.sequence {
                if heldSequence > sequence { return }
            } else if (held.updatedAt ?? held.at) > (matter.updatedAt ?? matter.at) { return }
        }
        // The write stream and the writer's readback meet here. An unchanged matter is no change, including a no-op tell/answer.
        guard reading[matter.id] != matter else { return }
        reading[matter.id] = matter
        byPhoneEvent[Self.phoneEvent(matter.id)] = matter.id
        if matter.owes["decide"]?.phase.isSettled == true, !Self.unsettledDeliveries(matter).isEmpty {
            let root = root
            ExperienceStore.record(root, matter.id) { store in
                guard let current = try await store.experience(matter.id) else { return }
                let keys = Self.unsettledDeliveries(current)
                if !keys.isEmpty { try await store.append(keys.map { .letGo(key: $0, reason: .cancelled) }, to: matter.id) }
            }
        }
        if reading.count > Self.bound {
            let settled = reading.values.filter { !$0.isOpen }.sorted { ($0.updatedAt ?? $0.at) < ($1.updatedAt ?? $1.at) }
            for old in settled.prefix(reading.count - Self.bound) {
                reading[old.id] = nil
                byPhoneEvent[Self.phoneEvent(old.id)] = nil
            }
        }
        for observer in observers.values { observer.yield(()) }
        NotificationCenter.default.post(ForPerson.DidChange())
    }

    /// Ordered with every other owner's writes to the same experience; the reading takes the result before the call returns.
    private func write(_ id: String, _ body: @escaping @Sendable (ExperienceStore) async throws -> Void) async throws {
        try await load()
        let failure = Mutex<Error?>(nil)
        await ExperienceStore.record(root, id) { store in
            do { try await body(store) } catch {
                failure.withLock { $0 = error }
                throw error
            }
        }.value
        if let error = failure.withLock({ $0 }) { throw error }
        if let fresh = try await ExperienceStore.at(root).experience(id), fresh.addressedTo.contains(Self.person) { feed(fresh) }
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    private static func unsettledDeliveries(_ matter: Experience) -> [String] {
        matter.owes.filter { $0.key.hasPrefix("deliver:") && !$0.value.phase.isSettled }.map(\.key).sorted()
    }


    /// A matter with a row is a card; the wire keeps the shape the user's phones already read.
    static func card(_ matter: Experience) -> InboxItemRecord? {
        guard let face = matter.face, let row = face.row, let from = face.from else { return nil }
        let reading = reading(matter)
        let ask = matter.owes["decide"] != nil
        let interaction = matter.evidence.first { $0.source.hasPrefix(Matter.conversations) }
        let conversation = matter.owes.values.lazy.compactMap { Door(address: $0.to) }.compactMap { door -> String? in
            if case .conversation(let session) = door { return session }
            return nil
        }.first
        var card = InboxItemRecord(
            id: matter.id, created_at: matter.at, source: from,
            severity: ask ? InboxItemRecord.waitingSeverity : row.tone == .failed ? "critical" : "info",
            title: row.title, summary: row.detail ?? "", detail: face.words == row.detail ? nil : face.words,
            relatedExecutionId: nil,
            related_approval_id: matter.evidence.first { $0.source == Matter.approvals }?.id,
            related_paths: Optional(face.artifacts.filter { $0.source == Matter.files }.map(\.id)).flatMap { $0.isEmpty ? nil : $0 },
            related_groups: nil,
            actions: (row.actions ?? []).map { InboxActionRecord(id: $0.id, label: $0.label, description: nil) },
            status: reading.rawValue, read_at: reading == .unread ? nil : matter.updatedAt,
            chat_session_id: conversation,
            presentation: InboxSourcePresentation(icon: row.symbol ?? "bell.fill", badge: row.value ?? from.uppercased(),
                                                  words: words(ask: ask, tone: row.tone), actLabel: nil),
            interaction_session_id: interaction.map { String($0.source.dropFirst(Matter.conversations.count)) },
            interaction_id: interaction?.id)
        card.relatedDelegationID = matter.evidence.first { $0.source == Matter.delegations }?.id
        return card
    }

    private static func words(ask: Bool, tone: PartFace.Tone?) -> String {
        if ask { return "Asking you" }
        switch tone {
        case .failed: return "Something went wrong"
        case .done: return "Done"
        default: return "A note from me"
        }
    }
}
