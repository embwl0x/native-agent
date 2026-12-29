import Synchronization
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ForPerson.swift` | Delivery and settlement at the original destination; restore once, share ordered matters, refresh Inbox cards and readers only on row changes and resolve exact matters durably by id |

extension Experience.Notice {
    package var speaks: Bool {
        switch self {
        case .requested, .immediate: true
        case .inbox, .onReturn: false
        }
    }
}

public actor ForPerson {
    public enum Reading: String, Sendable { case unread, read, archived, dismissed }
    public enum PutAway: String, Sendable { case archived, dismissed, resolved }
    public enum Filed: Sendable, Equatable { case born, refreshed, unchanged, settled }

    public struct Attempt: Sendable, Equatable {
        public let matter: String
        public let door: Door
        public let id: String
    }

    package static let sharedAlert = "alert"
    package static let phoneReceipts = "icloud/chat_delivery_receipts.sqlite"
    public static let person = "person"
    public struct DidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = ForPerson
        public let initial: Bool
        public init(initial: Bool = false) { self.initial = initial }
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
    private var cachedMatters: [Experience]?
    private var cachedItems: [InboxItemRecord]?
    private var byPhoneEvent: [String: String] = [:]
    private var windows = Windows()
    private var loaded: Task<Result<Void, Error>, Never>?
    private var loadFailed = false
    var days = Days()
    var caughtUp: [String: String] = [:]
    private var observers: [UUID: (inboxOnly: Bool, continuation: AsyncStream<Void>.Continuation)] = [:]

    private init(root: URL) { self.root = root }


    private func orderedMatters() -> [Experience] {
        if let cachedMatters { return cachedMatters }
        let matters = reading.values.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
        cachedMatters = matters
        return matters
    }

    private func inboxItems() -> [InboxItemRecord] {
        if let cachedItems { return cachedItems }
        let items = orderedMatters().filter(Self.isRow).compactMap(Self.card)
        cachedItems = items
        return items
    }

    public func matters() async throws -> [Experience] {
        try await load()
        return orderedMatters()
    }

    public func matter(_ id: String) async throws -> Experience? {
        try await load()
        if let held = reading[id] { return held }
        return try await ExperienceStore.at(root).experience(id).flatMap { $0.addressedTo.contains(Self.person) ? $0 : nil }
    }

    public nonisolated static func phoneEvent(_ id: String) -> String {
        NativeAgentDeviceEventIdentity.notification(userInfo: ["itemId": id])
    }

    public func matter(phoneEvent event: String) async throws -> Experience? {
        try await load()
        return byPhoneEvent[event.lowercased()].flatMap { reading[$0] }
    }

    public func inbox() async throws -> [InboxItemRecord] {
        try await load()
        return inboxItems()
    }

    package func inboxReading() async throws -> (matters: [Experience], items: [InboxItemRecord]) {
        try await load()
        return (orderedMatters(), inboxItems())
    }

    package func inboxCard(_ handle: String, fromDeskRead: Bool = false) async throws -> InboxItemRecord? {
        let cards = try await inbox()
        if !fromDeskRead, let exact = cards.first(where: { $0.id == handle }) { return exact }
        return cards.first { card in
            card.id == handle || (fromDeskRead && "card:" + card.id == handle)
                || card.interaction_id == handle || card.interaction_id.map { "card:" + $0 } == handle
                || card.related_approval_id == handle || card.related_approval_id.map { "approval:" + $0 } == handle
        }
    }

    package static func filedQuietly(_ matter: Experience) -> Bool {
        if matter.notice?.speaks == false { return true }
        var retired = false
        for (key, owed) in matter.owes where key.hasPrefix("deliver:") {
            guard owed.phase == .letGo else { return false }
            if owed.reason == .retired { retired = true }
        }
        return retired
    }

    package static let finishedPiece = "pursuit_result"

    public static func isRow(_ matter: Experience) -> Bool {
        if matter.known?.onToday == true { return true }
        guard matter.face?.from != finishedPiece else { return matter.known?.by == .seen }
        return matter.isReminder || matter.notice?.speaks == false || matter.owes["decide"] != nil || matter.face?.row?.tone == .failed || thread(matter) == nil
    }

    public static func thread(_ matter: Experience) -> Door? {
        let doors = matter.owes.values.compactMap { Door(address: $0.to) }.filter { $0 != .phone && $0 != .mac }
        if let door = doors.sorted(by: { $0.address < $1.address }).first { return door }
        guard let open = matter.face?.row?.open, case .chat(let session)? = FaceLink(open) else { return nil }
        return .conversation(session)
    }

    public func changes(inboxOnly: Bool = false, emitInitial: Bool = true) -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = (inboxOnly, continuation)
            if emitInitial { continuation.yield(()) }
            continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        }
    }

    public func owed(retrying: Bool = false) async throws -> [(matter: Experience, door: Door)] {
        try await matters().reversed().filter(Self.acceptsReservations).flatMap { matter in
            matter.owes.compactMap { key, owed -> (matter: Experience, door: Door)? in
                guard key.hasPrefix("deliver:"), Self.canReserveDelivery(owed.phase, retrying: retrying),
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
        return matter.known == nil && !Matter.ownDecisions.contains(matter.face?.from ?? "") ? .unread : .read
    }


    @discardableResult
    package func file(_ matter: Matter, doors: [Door], notice: Experience.Notice, steeredBy: [String] = ["unrecorded"]) async throws -> Filed {
        if let open = matter.open, !PartFace.isLink(open) {
            throw ToolFailureError("A matter's row leads only to a face link (chat:, message:<chat>/<message>, page:, approval:, card:, dream:, settings:accounts, url:https://, url:http://); "
                + "\(open) is none.",
                                   effects: .none, owner: "experiences:" + matter.id)
        }
        try await load()
        let filed = Mutex(Filed.unchanged)
        try await write(matter.id) { store in
            guard let current = try await store.experience(matter.id) else {
                var born = matter.born(doors: doors, steeredBy: steeredBy)
                born.notice = notice
                try await store.begin(born)
                filed.withLock { $0 = .born }
                return
            }
            if matter.from == Self.finishedPiece {
                let added = matter.evidence.filter { !current.evidence.contains($0) }
                guard !added.isEmpty else { return }
                try await store.append(added.map(ExperienceStore.Change.evidence), to: matter.id)
                filed.withLock { $0 = .refreshed }
                return
            }
            guard Self.reading(current) != .archived, Self.reading(current) != .dismissed else { filed.withLock { $0 = .settled }; return }
            let face = matter.face(at: current.face?.row?.at ?? current.at, open: current.face?.row?.open)
            guard current.face != face else { return }
            try await store.append([.face(face)], to: matter.id)
            filed.withLock { $0 = .refreshed }
        }
        return filed.withLock { $0 }
    }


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

    public func mark(_ id: String, progress: String) async throws {
        try await write(id) { store in try await store.append([.progress(progress)], to: id) }
    }

    public func putAway(_ id: String, _ how: PutAway) async throws {
        try await write(id) { store in
            guard let current = try await store.experience(id), current.outcome == nil else { return }
            let domain = how == .resolved ? current.face?.from ?? Self.person : Self.person
            let outcome = Experience.Outcome(domain: domain, status: how.rawValue, at: NativeTimestampFormat.fractionalZulu(Date()))
            try await Self.close(id, Close(accepted: nil, letGo: .cancelled, outcome: outcome), in: store)
        }
    }

    public func answered(_ id: String, evidence: Experience.Ref?, letGo reason: ObligationPhase.LetGo = .abandoned) async throws {
        try await write(id) { store in
            try await Self.close(id, Close(accepted: evidence, letGo: reason), in: store)
        }
    }

    @discardableResult
    package static func recordAnswer(_ root: URL, _ id: String, evidence: Experience.Ref?,
                                     letGo reason: ObligationPhase.LetGo = .abandoned) -> Task<Void, Never> {
        ExperienceStore.record(root, id, [.matter(id, Close(accepted: evidence, letGo: reason))])
    }

    public struct Close: Codable, Sendable, Equatable {
        public var changes: [ExperienceStore.Change]
        public var accepted: Experience.Ref?
        public var letGo: ObligationPhase.LetGo
        public var outcome: Experience.Outcome?

        public init(changes: [ExperienceStore.Change] = [], accepted: Experience.Ref?, letGo: ObligationPhase.LetGo = .abandoned,
                    outcome: Experience.Outcome? = nil) {
            self.changes = changes
            self.accepted = accepted
            self.letGo = letGo
            self.outcome = outcome
        }
    }

    static func close(_ id: String, _ close: Close, in store: isolated ExperienceStore) throws {
        guard let current = try store.standing(id) else { return }
        var changes = close.changes
        if current.owes["decide"] != nil || close.outcome != nil {
            if let outcome = close.outcome { changes.append(.outcome(outcome)) }
            if current.owes["decide"]?.phase.isSettled == false {
                changes.append(close.accepted.map { ExperienceStore.Change.obligation(key: "decide", phase: .accepted, evidence: $0) }
                    ?? .letGo(key: "decide", reason: close.letGo))
            }
            changes += deliveryClosures(current)
        }
        guard !changes.isEmpty else { return }
        try store.append(changes, to: id)
    }

    public func reserve(_ id: String, _ door: Door, retrying: Bool) async throws -> Attempt? {
        if door.surface != "conversation", let current = try await matter(id), isBehind(current) {
            try await retireNotice(current, because: .cancelled)
            return nil
        }
        let held = Mutex<String?>(nil)
        try await write(id) { store in
            let attempt = try await store.reserveDelivery(id, door, retrying: retrying)
            held.withLock { $0 = attempt }
        }
        return held.withLock { $0.map { Attempt(matter: id, door: door, id: $0) } }
    }

    public func started(_ attempt: Attempt) async throws -> Bool {
        let stands = Mutex(false)
        try await write(attempt.matter) { store in
            let key = attempt.door.key
            guard let owed = try await store.experience(attempt.matter)?.owes[key], owed.phase == .reserved, owed.attempt == attempt.id else { return }
            let destination = owed.to == attempt.door.address ? nil : attempt.door.address
            try await store.append([.obligation(key: key, phase: .dispatchStarted, attempt: attempt.id, to: destination)], to: attempt.matter)
            stands.withLock { $0 = true }
        }
        return stands.withLock { $0 }
    }

    public func finished(_ attempt: Attempt, _ phase: ObligationPhase, evidence: Experience.Ref? = nil) async throws {
        try await write(attempt.matter) { store in
            let key = attempt.door.key
            guard let current = try await store.experience(attempt.matter), let owed = current.owes[key],
                  !owed.phase.isSettled, owed.attempt == attempt.id else { return }
            let verdict: ExperienceStore.Change = phase == .letGo
                ? .letGo(key: key, reason: .cancelled) : .obligation(key: key, phase: phase, attempt: attempt.id, evidence: evidence)
            var changes = [verdict]
            if phase == .rejected, !Self.acceptsReservations(current) { changes.append(.letGo(key: key, reason: .cancelled)) }
            try await store.append(changes, to: attempt.matter)
        }
        if attempt.door == .phone, phase == .outcomeUnknown, evidence?.source == Self.sharedAlert,
           let member = reading[attempt.matter] {
            try await confirmAlerts([member])
        }
    }

    public func accepted(_ id: String, _ door: Door, evidence: Experience.Ref) async throws {
        try await write(id) { store in
            guard let owed = try await store.experience(id)?.owes[door.key], !owed.phase.isSettled else { return }
            try await store.append([.obligation(key: door.key, phase: .accepted, attempt: owed.attempt, evidence: evidence)], to: id)
        }
        if door == .phone {
            try await confirmAlerts(reading.values.filter { Self.alert($0) == id && $0.id != id })
        }
    }

    package static func alert(_ matter: Experience) -> String {
        matter.owes[Door.phone.key]?.evidence.flatMap { $0.source == sharedAlert ? $0.id : nil } ?? matter.id
    }

    private func confirmAlerts(_ members: [Experience]) async throws {
        guard !members.isEmpty else { return }
        for confirmed in try await Self.confirmAlerts(members, in: ExperienceStore.at(root)) { feed(confirmed) }
    }

    package func retireNotice(_ matter: Experience, because reason: ObligationPhase.LetGo = .retired) async throws {
        try await write(matter.id) { store in
            guard let current = try await store.experience(matter.id) else { return }
            let changes = Self.deliveryClosures(current, because: reason, keepingConversation: true)
            if !changes.isEmpty { try await store.append(changes, to: matter.id) }
        }
    }

    @discardableResult
    public func cancelUnstarted(_ id: String, _ door: Door, because reason: ObligationPhase.LetGo = .cancelled) async throws -> Bool {
        let cancelled = Mutex(false)
        try await write(id) { store in
            guard let owed = try await store.experience(id)?.owes[door.key], Self.canCancelDelivery(owed.phase) else { return }
            try await store.append([.letGo(key: door.key, reason: reason)], to: id)
            cancelled.withLock { $0 = true }
        }
        return cancelled.withLock { $0 }
    }


    private func load() async throws {
        if loaded == nil {
            let store = ExperienceStore.at(root)
            loaded = Task {
                let rows = await store.rows()
                let written = await store.written(addressedTo: Self.person)
                do {
                    let initial = try await Self.initialReading(store)
                    caughtUp = try await store.caughtUp()
                    days = initial.days
                    for matter in initial.reading { feed(matter, restoring: true) }
                    publish(initial: !loadFailed)
                    loadFailed = false
                    for matter in initial.open where !Self.acceptsReservations(matter) && !Self.deliveryClosures(matter).isEmpty {
                        ExperienceStore.record(root, matter.id) { store in
                            guard let current = try await store.experience(matter.id), !Self.acceptsReservations(current) else { return }
                            try await store.append(Self.deliveryClosures(current), to: matter.id)
                        }
                    }
                } catch {
                    loadFailed = true
                    self.loaded = nil
                    return .failure(error)
                }
                Task { for await matter in written { self.feed(matter) } }
                Task { await self.hearAnswers(rows) }
                return .success(())
            }
        }
        guard let loaded else { return }
        try await loaded.value.get()
    }

    private func feed(_ matter: Experience, restoring: Bool = false) {
        let earlier = reading[matter.id]
        if let earlier {
            if let heldSequence = earlier.sequence, let sequence = matter.sequence {
                if heldSequence > sequence { return }
            } else if (earlier.updatedAt ?? earlier.at) > (matter.updatedAt ?? matter.at) { return }
        }
        guard earlier != matter else { return }
        if let earlier { windows.remove(earlier) }
        reading[matter.id] = matter
        byPhoneEvent[Self.phoneEvent(matter.id)] = matter.id
        if let evicted = windows.admit(matter) {
            reading[evicted] = nil
            byPhoneEvent[Self.phoneEvent(evicted)] = nil
        }
        if !restoring { publish(inboxChanged: Self.isRow(matter) || earlier.map(Self.isRow) == true) }
    }

    func publish(initial: Bool = false, inboxChanged: Bool = true) {
        cachedMatters = nil
        if inboxChanged { cachedItems = nil }
        if !initial {
            for observer in observers.values where !observer.inboxOnly || inboxChanged {
                observer.continuation.yield(())
            }
        }
        NotificationCenter.default.post(ForPerson.DidChange(initial: initial), subject: self)
    }

    func write(_ id: String, _ body: @escaping @Sendable (ExperienceStore) async throws -> Void) async throws {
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

    private static func canCancelDelivery(_ phase: ObligationPhase) -> Bool {
        !phase.isSettled && phase != .dispatchStarted && phase != .outcomeUnknown
    }

    static func canReserveDelivery(_ phase: ObligationPhase, retrying: Bool) -> Bool {
        phase == .owed || retrying && (phase == .rejected || phase == .reserved)
    }

    static func acceptsReservations(_ matter: Experience) -> Bool {
        matter.outcome == nil && matter.owes["decide"]?.phase.isSettled != true
    }

    static func deliveryClosures(_ matter: Experience, because reason: ObligationPhase.LetGo = .cancelled,
                                 keepingConversation: Bool = false) -> [ExperienceStore.Change] {
        matter.owes.filter { key, obligation in
            guard key.hasPrefix("deliver:"), canCancelDelivery(obligation.phase) else { return false }
            if !keepingConversation { return true }
            guard let door = Door(address: obligation.to) else { return false }
            return door.surface != "conversation"
        }.keys.sorted().map { .letGo(key: $0, reason: reason) }
    }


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
            status: reading.rawValue, read_at: known(matter)?.at ?? (reading == .unread ? nil : matter.updatedAt),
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
