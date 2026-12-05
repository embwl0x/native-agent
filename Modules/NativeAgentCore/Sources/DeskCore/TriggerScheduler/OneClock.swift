import Synchronization
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `OneClock.swift` | Held deadlines, timed occurrences with durable consumption, and serialized delivery for saved source watches |

public actor OneClock {
    public struct Time: Codable, Sendable, Equatable {
        public var id: String
        public var rhythm: JSONValue?
        public var next: Date
        public var payload: JSONValue?
        var sourceDriven: Bool?
        package var isSourceDriven: Bool { sourceDriven == true }
        package var sourceDeadline: Date?
        var deliveryDate: Date? { isSourceDriven ? sourceDeadline : next }
        fileprivate var sourceDeclaredAt: ContinuousClock.Instant?
        /// Consumption belongs to the clock too: ending a one-shot leaves evidence, not an absent id that restore could replay.
        var delivered: Date?
        var lastSourceFire: JSONValue?
        /// An ended time has no pending work. Withdrawal can end a time without inventing a delivery.
        var ended: Bool?
        var isPending: Bool { ended != true }
        /// Live projection provenance travels with a time across the caller/clock suspension. It is not part of the saved wire shape.
        fileprivate var projectionZone = TimeZone.current
        fileprivate var localDay: String?
        /// No projection zone persists; a zone change while quit cannot recover the pending civil occurrence from this shape (deferred).
        private enum CodingKeys: String, CodingKey { case id, rhythm, next, payload, sourceDriven, sourceDeadline, delivered, lastSourceFire, ended }

        public init(id: String, rhythm: JSONValue? = nil, next: Date, zone: TimeZone = .current, localDay: String? = nil, payload: JSONValue? = nil) {
            projectionZone = zone
            self.localDay = localDay
            self.id = id; self.rhythm = rhythm; self.next = next; self.payload = payload
        }

        public var owner: String { String(id.prefix { $0 != ":" }) }

        public static func == (lhs: Time, rhs: Time) -> Bool {
            lhs.id == rhs.id && lhs.rhythm == rhs.rhythm && lhs.next == rhs.next && lhs.payload == rhs.payload
                && lhs.sourceDriven == rhs.sourceDriven && lhs.sourceDeadline == rhs.sourceDeadline
                && lhs.delivered == rhs.delivered && lhs.lastSourceFire == rhs.lastSourceFire && lhs.ended == rhs.ended
        }

        fileprivate mutating func resolve(in zone: TimeZone) throws {
            guard zone != projectionZone else { return }
            if isPending, let localDay {
                guard let date = NativeTimestampFormat.parseCalendarDay(localDay, timeZone: zone) else {
                    throw TriggerSchedulerError.persistenceFailure("Calendar day \(localDay) cannot be resolved in \(zone.identifier).")
                }
                next = date
            } else if isPending, let fields = rhythm?.objectValue,
               ["hourly", "daily", "weekly", "monthly", "cron"].contains(SchedulerJobNormalizer.scheduleType(fields)) {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = projectionZone
                let civil = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: next)
                calendar.timeZone = zone
                guard let resolved = calendar.date(from: civil) else {
                    throw TriggerSchedulerError.persistenceFailure("Calendar occurrence \(id) cannot be resolved in \(zone.identifier).")
                }
                next = resolved
            }
            projectionZone = zone
        }
    }

    public typealias Deliver = @Sendable (_ time: Time, _ occurrence: Date) async -> Void
    public typealias Wake = @Sendable (_ id: String, _ at: Date) async -> Void

    private static let clocks = Mutex([String: OneClock]())

    public static func at(_ dataRoot: URL) -> OneClock {
        let key = dataRoot.standardizedFileURL.path
        return clocks.withLock { clocks in
            if let clock = clocks[key] { return clock }
            let clock = OneClock(dataRoot: dataRoot)
            clocks[key] = clock
            return clock
        }
    }

    private let dataRoot: URL
    private var loaded: [String: Time]?
    private var loadedZone: TimeZone?
    private var handlers: [String: (deliver: Deliver, attached: ContinuousClock.Instant)] = [:]
    private var held: [String: (at: Date, wake: Wake)] = [:]
    private var heldOrder: [String: UInt64] = [:]
    private var deliveries: [UUID: Task<Void, Never>]? = [:]
    private var sourceTails: [String: UUID] = [:]
    private var withdrawingSources: Set<String> = []
    private var droppedSignals: [String: ContinuousClock.Instant] = [:]
    private var deadline: Task<Void, Never>?
    private var heldDeadline: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    private init(dataRoot: URL) { self.dataRoot = dataRoot }

    var url: URL { dataRoot.appendingPathComponent("clock/times.json") }

    public func handle(_ owner: String, _ deliver: @escaping Deliver) async {
        await handle(owner, attached: .now, deliver)
    }

    package func handle(_ owner: String, attached: ContinuousClock.Instant, _ deliver: @escaping Deliver) async {
        handlers[owner] = (deliver, attached)
        if observers.isEmpty { observeClockChanges() }
        await fire()
    }

    public func release(_ owner: String) async {
        handlers[owner] = nil
        let tasks = sourceTails.filter { $0.key.hasPrefix(owner + ":") }.values.compactMap { deliveries?[$0] }
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    public func hold(_ id: String, until: Date, order: UInt64, _ wake: @escaping Wake) {
        guard deliveries != nil, until.timeIntervalSinceReferenceDate.isFinite, order >= heldOrder[id, default: 0] else { return }
        heldOrder[id] = order
        held[id] = (until, wake)
        fireHeld()
    }

    public func release(held id: String, order: UInt64) {
        guard order >= heldOrder[id, default: 0] else { return }
        heldOrder[id] = order
        guard held.removeValue(forKey: id) != nil else { return }
        fireHeld()
    }

    private func fireHeld() {
        guard deliveries != nil else { return }
        let now = Date()
        for (id, time) in held where time.at <= now {
            held[id] = nil
            let deliveryID = UUID()
            deliveries?[deliveryID] = Task.detached {
                await time.wake(id, time.at)
                await self.delivered(deliveryID)
            }
        }
        armHeld()
    }

    private func armHeld() {
        guard deliveries != nil else { return }
        heldDeadline?.cancel()
        guard let earliest = held.values.lazy.map({ $0.at }).min() else { heldDeadline = nil; return }
        heldDeadline = Task { [weak self] in
            let boundedDelay = min(max(0, earliest.timeIntervalSinceNow), Double(Int64.max / 1_000_000_000))
            do { if boundedDelay > 0 { try await Task.sleep(for: .seconds(boundedDelay)) } }
            catch { return }
            guard !Task.isCancelled else { return }
            await self?.fireHeld()
        }
    }

    package func finishScheduledDeliveries() async {
        guard let admitted = deliveries else { return }
        deliveries = nil
        deadline?.cancel()
        heldDeadline?.cancel()
        for task in admitted.values { task.cancel() }
        for task in admitted.values { await task.value }
    }

    private func delivered(_ id: UUID) {
        deliveries?[id] = nil
    }

    @discardableResult
    public func declare(_ time: Time, creating: Bool = false) async throws -> Time {
        let zone = TimeZone.current
        var time = time
        try time.resolve(in: zone)
        var times = try read(in: zone)
        // Only a pending time holds its id; an ended one (cancelled, finished) frees it, and its delivery history carries over below.
        if creating, let existing = times[time.id], existing.ended != true {
            throw TriggerSchedulerError.schedulerInvalid("A scheduled read with id \(time.id) already exists; cancel it first or choose another id",
                                                         path: "$.id")
        }
        if let previous = times[time.id]?.delivered,
           time.delivered.map({ $0 < previous }) ?? true {
            time.delivered = previous
            if !time.isSourceDriven, time.next <= previous, let rhythm = time.rhythm {
                guard case .object(let fields) = rhythm,
                      SchedulerJobNormalizer.rhythmKinds.contains(SchedulerJobNormalizer.scheduleType(fields)) else {
                    throw TriggerSchedulerError.persistenceFailure("Clock time \(time.id) has an invalid recurring rhythm.")
                }
                time.next = try SchedulerJobNormalizer.checkedNextOccurrence(fields, after: previous, zone: zone)
                time.ended = nil
            } else if !time.isSourceDriven {
                time.ended = time.next <= previous ? true : nil
            }
        }
        guard times[time.id] != time else {
            if times[time.id]?.localDay != time.localDay { loaded?[time.id] = time }
            return time
        }
        times[time.id] = time
        try save(times)
        if time.isSourceDriven {
            time.sourceDeclaredAt = .now
            loaded?[time.id] = time
        } else {
            await fire()
        }
        return time
    }

    public func deliverNow(_ id: String) async throws -> Bool {
        try await deliverNow(id, when: { _ in true })
    }

    func deliverSource(_ id: String, signalledAt: ContinuousClock.Instant) async throws {
        _ = try await deliverNow(id, signalledAt: signalledAt, when: { $0.isSourceDriven })
    }

    func deliverNow(_ id: String, signalledAt: ContinuousClock.Instant? = nil,
                    when eligible: @escaping @Sendable (Time) -> Bool) async throws -> Bool {
        guard !Task.isCancelled, deliveries != nil, let time = try read()[id], time.isPending, eligible(time),
              let handler = handlers[time.owner] else { return false }
        guard time.isSourceDriven else {
            await handler.deliver(time, Date())
            return true
        }
        if withdrawingSources.contains(id) { droppedSignals[id] = signalledAt ?? .now }
        guard !withdrawingSources.contains(id),
              signalledAt.map({ $0 >= max(handler.attached, time.sourceDeclaredAt ?? handler.attached) }) ?? true else { return false }
        let wake = signalledAt.map { $0 > handler.attached } == true ? "change" : nil
        await enqueueSource(time, wake: wake, handler: handler).value
        return true
    }

    static func fireEvidence(at: Date, wake: String) -> JSONValue {
        .object(["at": .string(NativeTimestampFormat.fractionalUTCOffset(at)), "wake": .string(wake)])
    }

    private func enqueueSource(_ time: Time, wake: String?, handler: (deliver: Deliver, attached: ContinuousClock.Instant)) -> Task<Void, Never> {
        let id = time.id
        let made = time.payload?.objectValue?["made"]
        let previous = sourceTails[id].flatMap { deliveries?[$0] }
        let deliveryID = UUID()
        let task = Task {
            await withTaskCancellationHandler {
                if let previous { await previous.value }
            } onCancel: {
                previous?.cancel()
            }
            if !Task.isCancelled, var times = loaded, var current = times[id], current.isPending, current.isSourceDriven,
               current.payload?.objectValue?["made"] == made, handlers[current.owner]?.attached == handler.attached {
                let at = Date()
                if let wake {
                    current.lastSourceFire = Self.fireEvidence(at: at, wake: wake)
                    times[id] = current
                    do { try save(times) }
                    catch {
                        ModuleLog.app("[clock] could not record watch fire %@: %@", id, error.localizedDescription)
                    }
                }
                await handler.deliver(current, at)
            }
            if sourceTails[id] == deliveryID { sourceTails[id] = nil }
            delivered(deliveryID)
        }
        sourceTails[id] = deliveryID
        deliveries?[deliveryID] = task
        return task
    }

    public func revise(_ id: String, _ change: @Sendable (Time) throws -> JSONValue?) throws -> Bool {
        var times = try read()
        guard var time = times[id], time.isPending, let payload = try change(time) else { return false }
        time.payload = payload
        times[id] = time
        try save(times)
        return true
    }

    func setSourceDeadline(_ deadline: Date?, for delivered: Time) async throws {
        var times = try read()
        guard var time = times[delivered.id], time.isPending, time.isSourceDriven, !withdrawingSources.contains(delivered.id),
              time.payload?.objectValue?["made"] == delivered.payload?.objectValue?["made"],
              time.sourceDeadline != deadline else { return }
        time.sourceDeadline = deadline
        times[time.id] = time
        try save(times)
        await fire()
    }
    public func withdraw(_ id: String) async throws {
        _ = try await withdraw(id, when: { _ in true })
    }

    func withdraw(_ id: String, when eligible: @Sendable (Time) -> Bool) async throws -> Bool {
        let outcome: Result<Bool, Error>
        do { outcome = .success(try await withdrawing(id, when: eligible)) } catch { outcome = .failure(error) }
        if !withdrawingSources.contains(id), let at = droppedSignals.removeValue(forKey: id), (try? outcome.get()) != true {
            _ = try? await deliverNow(id, signalledAt: at, when: { $0.isSourceDriven })
        }
        return try outcome.get()
    }

    private func withdrawing(_ id: String, when eligible: @Sendable (Time) -> Bool) async throws -> Bool {
        var times = try read()
        guard var time = times[id], time.isPending, eligible(time) else { return false }
        let isSourceDriven = time.isSourceDriven
        if isSourceDriven {
            guard withdrawingSources.insert(id).inserted else { return false }
        }
        defer { if isSourceDriven { withdrawingSources.remove(id) } }
        if isSourceDriven, let tail = sourceTails[id], let task = deliveries?[tail] {
            task.cancel()
            await task.value
            times = try read()
            guard let current = times[id], current.isPending, eligible(current) else { return false }
            time = current
        }
        // Withdrawing future work does not erase an occurrence already consumed, or the fact that this id was accounted for.
        let hadSourceDeadline = time.sourceDeadline != nil
        time.ended = true
        time.sourceDeadline = nil
        if let delivered = time.delivered { time.next = delivered }
        times[id] = time
        try save(times)
        if !isSourceDriven || hadSourceDeadline { await fire() }
        return true
    }

    public func times(owner: String) throws -> [Time] {
        try read().values.filter { $0.owner == owner && $0.isPending }.sorted { $0.next < $1.next }
    }

    /// Deliver what is due, moving each time to its next occurrence first, then arm the one deadline.
    private func fire() async {
        guard deliveries != nil else { return }
        let now = Date()
        let zone = TimeZone.current
        var times: [String: Time]
        do { times = try read(in: zone) } catch {
            await failed(operation: "clock:read", owner: url.path, error: error)
            return
        }
        var due: [(time: Time, handler: (deliver: Deliver, attached: ContinuousClock.Instant))] = []
        var failedRecurrences: [(id: String, cause: String)] = []
        for var time in times.values.sorted(by: { ($0.deliveryDate ?? .distantFuture) < ($1.deliveryDate ?? .distantFuture) }) {
            guard time.isPending, let at = time.deliveryDate, at <= now, !withdrawingSources.contains(time.id),
                  let handler = handlers[time.owner] else { continue }
            let pending = time
            if time.isSourceDriven {
                time.sourceDeadline = nil
                times[time.id] = time
                due.append((pending, handler))
                continue
            }
            do {
                if let rhythm = time.rhythm {
                    guard case .object(let fields) = rhythm,
                          SchedulerJobNormalizer.rhythmKinds.contains(SchedulerJobNormalizer.scheduleType(fields)) else {
                        throw TriggerSchedulerError.persistenceFailure("Clock time \(time.id) has an invalid recurring rhythm.")
                    }
                    time.next = try SchedulerJobNormalizer.checkedNextOccurrence(fields, after: now, zone: zone)
                } else {
                    time.ended = true
                }
            } catch {
                failedRecurrences.append((time.id, error.localizedDescription))
                continue
            }
            due.append((pending, handler))
            time.delivered = pending.next
            times[time.id] = time
        }
        if !due.isEmpty {
            do { try save(times) } catch {
                await failed(operation: "clock:save", owner: url.path, error: error)
                return
            }
            for (time, handler) in due {
                if time.isSourceDriven {
                    _ = enqueueSource(time, wake: "clock", handler: handler)
                    continue
                }
                let id = UUID()
                deliveries?[id] = Task.detached {
                    await handler.deliver(time, time.next)
                    await self.delivered(id)
                }
            }
        }
        arm(times, excluding: Set(failedRecurrences.map(\.id)))
        await RepairOwed.settle(dataRoot, operation: "clock:read", evidence: .init(source: "clock", id: url.path)).value
        if !due.isEmpty {
            await RepairOwed.settle(dataRoot, operation: "clock:save", evidence: .init(source: "clock", id: url.path)).value
        }
        for (time, _) in due {
            await RepairOwed.settle(dataRoot, operation: "clock:recurrence:" + time.id,
                                   evidence: .init(source: "clock", id: time.id)).value
        }
        for failure in failedRecurrences {
            await RepairOwed.owe(dataRoot, id: "clock:recurrence:" + failure.id, kind: .run,
                                 operation: "clock:recurrence:" + failure.id, owner: failure.id,
                                 words: "The clock cannot calculate \(failure.id)'s next occurrence: \(failure.cause)",
                                 lever: "Repair \(url.path), then redeclare the time or relaunch NativeAgent.").value
        }
    }

    private func failed(operation: String, owner: String, error: any Error) async {
        deadline?.cancel()
        await RepairOwed.owe(dataRoot, id: operation, kind: .run, operation: operation, owner: owner,
                             words: "The clock could not complete \(operation): \(error.localizedDescription)",
                             lever: "Repair \(url.path), then redeclare the time or relaunch NativeAgent.").value
    }

    private func arm(_ times: [String: Time], excluding failed: Set<String>) {
        deadline?.cancel()
        guard let earliest = times.values.filter({
            $0.isPending && handlers[$0.owner] != nil && !failed.contains($0.id) && !withdrawingSources.contains($0.id)
        }).compactMap(\.deliveryDate).min()
        else { deadline = nil; return }
        let delay = min(max(0, earliest.timeIntervalSinceNow), 31_536_000)
        deadline = Task { [weak self] in
            // Continuous time runs through the Mac's sleep, so a time passed while asleep fires on waking.
            do { if delay > 0 { try await Task.sleep(for: .seconds(delay)) } }
            catch { return }
            guard !Task.isCancelled else { return }
            await self?.fire()
        }
    }

    /// A zone change resolves each pending calendar occurrence's civil minute in the new zone before comparing or arming its instant.
    private func observeClockChanges() {
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                // TimeZone.current is cached for the process; a Mac that travels must read its new zone everywhere at once.
                if name == .NSSystemTimeZoneDidChange { NSTimeZone.resetSystemTimeZone() }
                Task { await self?.fire() }
                if name == .NSSystemClockDidChange { Task { await self?.fireHeld() } }
            })
        }
    }

    private func read(in zone: TimeZone = .current) throws -> [String: Time] {
        if let loaded {
            if loadedZone == zone { return loaded }
            return try resolveZone(loaded, in: zone)
        }
        let times: [Time]
        do { times = try JSONDecoder().decode([Time].self, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { times = [] }
        let keyed = try Self.keyed(times, decodedIn: zone)
        loaded = keyed
        loadedZone = zone
        return keyed
    }

    static func keyed(_ times: [Time], decodedIn zone: TimeZone? = nil) throws -> [String: Time] {
        var keyed: [String: Time] = [:]
        for var time in times {
            guard keyed[time.id] == nil else {
                throw TriggerSchedulerError.persistenceFailure("The clock contains duplicate identity \(time.id); repair clock/times.json.")
            }
            if let zone { time.projectionZone = zone }
            keyed[time.id] = time
        }
        return keyed
    }

    private func resolveZone(_ times: [String: Time], in zone: TimeZone) throws -> [String: Time] {
        var resolved = times
        do {
            for id in times.keys { try resolved[id]?.resolve(in: zone) }
            if resolved != times { try save(resolved) }
            else { loaded = resolved }
            loadedZone = zone
            return resolved
        } catch {
            deadline?.cancel()
            throw error
        }
    }

    private func save(_ times: [String: Time]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try CredentialFileLock.withLock(url) {
            try SwiftNativePersistenceCore.writeDataAtomicDurable(encoder.encode(times.values.sorted { $0.id < $1.id }), to: url)
        }
        loaded = times
    }
}
