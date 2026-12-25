import Synchronization
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `OneClock.swift` | Held deadlines, occurrences consumed and owed to their own declaration in one save and offered (a marked declaration's one at a time) until their owner accepts; a scheduled read keeps on its own row that its last read failed, since when and why |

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
        var delivered: Date?
        var acceptances: [Acceptance]?
        var retired: [Settlement]?
        package var cancelled: Bool?
        package var owed: [Date]?
        var lastSourceFire: JSONValue?
        var ended: Bool?
        package private(set) var failure: Failure?
        package struct Failure: Codable, Sendable, Equatable { package var at: Date; package var words: String }
        package var isPending: Bool { ended != true }
        private(set) var projectionZone: TimeZone?
        var queueZone: TimeZone?
        fileprivate var assumedProjectionZone: TimeZone?
        fileprivate var localDay: String?
        private enum CodingKeys: String, CodingKey {
            case id, rhythm, next, payload, sourceDriven, sourceDeadline, delivered, acceptances, retired, cancelled, owed, lastSourceFire, ended, failure, projectionZone, localDay
        }

        public init(id: String, rhythm: JSONValue? = nil, next: Date, zone: TimeZone = .current, localDay: String? = nil, payload: JSONValue? = nil) {
            projectionZone = zone
            self.localDay = localDay
            self.id = id; self.rhythm = rhythm; self.next = next; self.payload = payload
        }

        private static let declarationStampKey = "since"

        init(id: String, next: Date, declarationStamp: String) {
            self.init(id: id, next: next, payload: .object([Self.declarationStampKey: .string(declarationStamp)]))
        }

        package var declarationStamp: String? {
            payload?.objectValue?["made"]?.stringValue ?? payload?.objectValue?[Self.declarationStampKey]?.stringValue
        }

        func sharesDeliveryHistory(with time: Time) -> Bool {
            id == time.id && declarationStamp == time.declarationStamp
        }

        public var owner: String { String(id.prefix { $0 != ":" }) }

        public static func == (lhs: Time, rhs: Time) -> Bool {
            lhs.id == rhs.id && lhs.rhythm == rhs.rhythm && lhs.next == rhs.next && lhs.payload == rhs.payload
                && lhs.sourceDriven == rhs.sourceDriven && lhs.sourceDeadline == rhs.sourceDeadline
                && lhs.delivered == rhs.delivered && lhs.owed == rhs.owed && lhs.lastSourceFire == rhs.lastSourceFire && lhs.ended == rhs.ended
                && lhs.acceptances == rhs.acceptances && lhs.cancelled == rhs.cancelled && lhs.retired == rhs.retired
                && lhs.failure == rhs.failure && lhs.projectionZone == rhs.projectionZone && lhs.localDay == rhs.localDay
        }

        fileprivate mutating func answered(failing words: String?) {
            failure = words.map { Failure(at: failure?.at ?? Date(), words: $0) }
        }

        package func stoppedRecurring(at now: Date = Date()) -> (any Error)? {
            guard isPending, !isSourceDriven, next <= now, let rhythm else { return nil }
            guard case .object(let fields) = rhythm else {
                return TriggerSchedulerError.persistenceFailure("Clock time \(id) has an invalid recurring rhythm.")
            }
            do { _ = try OneClock.nextOccurrence(fields, after: now, zone: .current); return nil } catch { return error }
        }

        mutating func owe(_ instant: Date) {
            guard !accepted(instant), owed?.contains(instant) != true else { return }
            owed = ((owed ?? []) + [instant]).sorted()
        }

        mutating func mergePendingOccurrence(from time: Time, in zone: TimeZone) throws {
            let targetUnconsumed = delivered.map { next > $0 } ?? true
            if time.isPending, !time.isSourceDriven, time.rhythm == rhythm, time.localDay == localDay,
               delivered.map({ time.next > $0 }) ?? true {
                if targetUnconsumed {
                    var target = self
                    var candidate = time
                    try target.resolve(in: zone)
                    try candidate.resolve(in: zone)
                    guard candidate.next > target.next else { return }
                }
                next = time.next
                projectionZone = time.projectionZone
            } else if let delivered, !targetUnconsumed {
                next = delivered
                ended = true
            }
        }

        fileprivate mutating func advance(_ fields: [String: JSONValue], after date: Date, in zone: TimeZone) throws {
            advance(to: try SchedulerJobNormalizer.checkedNextOccurrence(fields, after: date, zone: zone), in: zone)
        }

        fileprivate mutating func advance(to date: Date, in zone: TimeZone) {
            next = date
            projectionZone = zone
            assumedProjectionZone = nil
            localDay = nil
        }

        private static func followsLocalClock(_ rhythm: JSONValue?) -> Bool {
            guard let fields = rhythm?.objectValue else { return false }
            return ["hourly", "daily", "weekly", "monthly", "cron"].contains(SchedulerJobNormalizer.scheduleType(fields))
        }

        package mutating func bindQueueRhythm(_ declared: JSONValue?, in zone: TimeZone = .current) {
            queueZone = Self.followsLocalClock(declared) ? zone : nil
            guard queueZone != nil, let projectionZone, projectionZone != zone, var series = acceptances,
                  series.contains(where: { $0.zone == nil }) else { return }
            for index in series.indices where series[index].zone == nil { series[index].zone = projectionZone }
            acceptances = series
        }

        fileprivate mutating func resolve(in zone: TimeZone) throws {
            guard isPending else { return }
            let from = projectionZone ?? assumedProjectionZone
            if projectionZone == nil { assumedProjectionZone = zone }
            if let localDay {
                guard let date = NativeTimestampFormat.parseCalendarDay(localDay, timeZone: zone) else {
                    throw TriggerSchedulerError.persistenceFailure("Calendar day \(localDay) cannot be resolved in \(zone.identifier).")
                }
                guard zone != from else { return }
                next = date
            } else if let from, zone != from, Self.followsLocalClock(rhythm) {
                if owner == MyQueue.clockOwner { bindQueueRhythm(rhythm, in: zone) }
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = from
                let civil = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: next)
                calendar.timeZone = zone
                guard let resolved = calendar.date(from: civil) else {
                    throw TriggerSchedulerError.persistenceFailure("Calendar occurrence \(id) cannot be resolved in \(zone.identifier).")
                }
                next = resolved
            } else {
                return
            }
            projectionZone = zone
            assumedProjectionZone = nil
        }
    }

    public typealias Deliver = @Sendable (_ time: Time, _ occurrence: Date) async throws -> Void
    public typealias Wake = @Sendable (_ id: String, _ at: Date) async -> Void
    private typealias Handler = (deliver: Deliver, attached: ContinuousClock.Instant, spacing: (@Sendable () throws -> TimeInterval)?)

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
    private var queueWake: (@Sendable () async -> Void)?
    private var handlers: [String: Handler] = [:]
    private var held: [String: (at: Date, wake: Wake)] = [:]
    private var heldOrder: [String: UInt64] = [:]
    private var deliveries: [UUID: Task<Void, Never>]? = [:]
    private var offers: [String: Task<Void, Never>] = [:]
    private var owedTails: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var sourceTails: [String: UUID] = [:]
    private var withdrawingIDs: Set<String> = []
    private var droppedSignals: [String: ContinuousClock.Instant] = [:]
    private var deadline: Task<Void, Never>?
    private var heldDeadline: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    private init(dataRoot: URL) { self.dataRoot = dataRoot }

    var url: URL { Self.savedTimesURL(dataRoot: dataRoot) }

    package static func savedTimesURL(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("clock/times.json")
    }

    public func handle(_ owner: String, _ deliver: @escaping Deliver) async {
        await handle(owner, attached: .now, deliver)
    }

    package func handle(_ owner: String, attached: ContinuousClock.Instant, spacing: (@Sendable () throws -> TimeInterval)? = nil,
                        _ deliver: @escaping Deliver) async {
        handlers[owner] = (deliver, attached, spacing)
        if observers.isEmpty { observeClockChanges() }
        await fire()
        if let loaded { offer(loaded) }
    }

    package func observeQueue(_ wake: @escaping @Sendable () async -> Void) async {
        queueWake = wake
        if observers.isEmpty { observeClockChanges() }
        await fire()
    }

    package func queueTimes() throws -> [String: Time] {
        try read().filter { $0.value.owner == MyQueue.clockOwner }
    }

    package func reconcileQueue(_ times: [String: Time], from before: [String: Time], revision: UInt64) async throws -> Bool {
        var all = try read()
        guard DeskStore.currentRevision == revision, before == all.filter({ $0.value.owner == MyQueue.clockOwner }) else { return false }
        guard times != before else { return true }
        for id in before.keys { all[id] = nil }
        for time in times.values where time.owner == MyQueue.clockOwner { all[time.id] = time }
        try save(all)
        await fire()
        return true
    }

    public func release(_ owner: String) async {
        if owner == MyQueue.clockOwner { queueWake = nil }
        handlers[owner] = nil
        for (key, task) in offers where key.hasPrefix(owner + ":") { task.cancel() }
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
        for task in offers.values { task.cancel() }
        for task in admitted.values { task.cancel() }
        for task in admitted.values { await task.value }
    }

    private func delivered(_ id: UUID) {
        deliveries?[id] = nil
    }

    private static func offerKey(_ time: Time, _ instant: Date) -> String {
        time.id + "@" + String(instant.timeIntervalSince1970) + "#" + (time.declarationStamp ?? "")
    }

    private func offer(_ times: [String: Time]) {
        guard deliveries != nil else { return }
        for time in times.values where !withdrawingIDs.contains(time.id) {
            guard let owed = time.owed, let handler = handlers[time.owner] else { continue }
            for instant in owed where offers[Self.offerKey(time, instant)] == nil {
                offers[Self.offerKey(time, instant)] = time.isSourceDriven
                    ? enqueueSource(time, wake: "clock", handler: handler, owed: instant)
                    : enqueueOwed(time, instant, handler: handler)
            }
        }
    }

    private static func tailKey(_ time: Time) -> String? {
        time.declarationStamp.map { time.id + "#" + $0 }
    }

    private func tail(_ time: Time, token: UUID, _ task: Task<Void, Never>) {
        if let key = Self.tailKey(time) { owedTails[key] = (token, task) }
    }

    private func untail(_ time: Time, token: UUID) {
        if let key = Self.tailKey(time), owedTails[key]?.token == token { owedTails[key] = nil }
    }

    private func enqueueOwed(_ time: Time, _ instant: Date, handler: Handler) -> Task<Void, Never> {
        let id = time.id, stamp = time.declarationStamp, key = Self.offerKey(time, instant)
        let previous = Self.tailKey(time).flatMap { owedTails[$0]?.task }
        let token = UUID()
        let task = Task {
            await previous?.value
            if !Task.isCancelled, let current = try? read()[id], current.declarationStamp == stamp,
               current.owed?.contains(instant) == true {
                do {
                    try await handler.deliver(current, instant)
                    accepted(current, instant)
                } catch {
                    unaccepted(current, instant, error)
                }
            } else {
                offers[key] = nil
            }
            untail(time, token: token)
        }
        tail(time, token: token, task)
        return task
    }

    private func unaccepted(_ time: Time, _ instant: Date, _ error: any Error) {
        offers[Self.offerKey(time, instant)] = nil
        guard !(error is CancellationError) else { return }
        ModuleLog.app("[clock] %@ at %@ stays owed: %@", time.id, NativeTimestampFormat.fractionalUTCOffset(instant), error.localizedDescription)
    }

    private func accepted(_ delivered: Time, _ instant: Date) {
        offers[Self.offerKey(delivered, instant)] = nil
        let id = delivered.id
        do {
            var times = try read()
            guard var time = times[id], time.declarationStamp == delivered.declarationStamp,
                  let owed = time.owed, owed.contains(instant) else { return }
            time.accept(instant)
            times[id] = time
            try save(times)
        } catch {
            ModuleLog.app("[clock] could not record that %@'s owner took its occurrence; it stays owed: %@", id, error.localizedDescription)
        }
    }

    @discardableResult
    public func declare(_ time: Time, creating: Bool = false) async throws -> Time {
        try await declare(time, creating: creating, spacing: nil)
    }

    @discardableResult
    package func declare(_ time: Time, creating: Bool = false, spacing: (@Sendable () throws -> TimeInterval)?) async throws -> Time {
        let (time, changed, repaired) = try CredentialFileLock.withLock(url) {
            try storeDeclaration(time, creating: creating, spacing: spacing)
        }
        if changed && (!time.isSourceDriven || repaired) { await fire() }
        return time
    }

    private func storeDeclaration(_ time: Time, creating: Bool, spacing: (@Sendable () throws -> TimeInterval)?) throws
        -> (Time, changed: Bool, repaired: Bool) {
        let zone = TimeZone.current
        var time = time
        try time.resolve(in: zone)
        let bytes: Data?
        do { bytes = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { bytes = nil }
        var times: [String: Time]
        let damaged: Bool
        switch Result(catching: { try Self.decodeSavedTimes(bytes) }) {
        case .success(let saved):
            _ = try Self.resolvingZone(saved, in: zone)
            times = if loaded == nil { try resolveZone(saved, in: zone) } else { try read(in: zone) }
            damaged = false
        case .failure:
            times = [:]
            damaged = true
        }
        let existing = times[time.id]
        if let existing {
            if time.sharesDeliveryHistory(with: existing) {
                time.owed = existing.owed
                time.acceptances = existing.acceptances
            }
            time.keepSettlements(from: existing)
        }
        if creating, let existing, existing.isPending {
            throw TriggerSchedulerError.schedulerInvalid("A scheduled read with id \(time.id) already exists; cancel it first or choose another id",
                                                         path: "$.id")
        }
        if creating, let existing, existing.owed != nil {
            throw TriggerSchedulerError.schedulerInvalid("The scheduled read \(time.id) still owes a fired occurrence its owner has not taken; "
                + "schedule.cancel {job_id:\"\(time.id)\"} retires it, or choose another id", path: "$.id")
        }
        if spacing != nil, let existing, existing.isPending, time.rhythm == existing.rhythm {
            time.next = existing.next
        }
        if let existing, time.sharesDeliveryHistory(with: existing), let previous = existing.delivered,
           time.delivered.map({ $0 < previous || (spacing != nil && $0 == previous) }) ?? true {
            time.delivered = previous
            if !time.isSourceDriven, let rhythm = time.rhythm, time.next <= previous || spacing != nil {
                let next = try nextOccurrence(rhythm, for: time, after: previous, zone: zone, spacing: spacing, keeping: time.next)
                if next != time.next { time.advance(to: next, in: zone) }
                time.ended = nil
            } else if !time.isSourceDriven {
                time.ended = time.next <= previous ? true : nil
            }
        }
        guard times[time.id] != time else { return (time, false, false) }
        times[time.id] = time
        try save(times, replacingDamaged: damaged)
        if time.isSourceDriven {
            time.sourceDeclaredAt = .now
            loaded?[time.id] = time
        }
        return (time, true, damaged)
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
            guard Self.tailKey(time) != nil else {
                try await handler.deliver(time, Date())
                return true
            }
            guard !withdrawingIDs.contains(id) else { return false }
            let previous = Self.tailKey(time).flatMap { owedTails[$0]?.task }
            let token = UUID()
            let run = Task { () -> Result<Bool, any Error> in
                await previous?.value
                let outcome: Result<Bool, any Error>
                if Task.isCancelled {
                    outcome = .failure(CancellationError())
                } else if let current = try? read()[id], current.isPending, current.declarationStamp == time.declarationStamp {
                    do { try await handler.deliver(current, Date()); outcome = .success(true) } catch { outcome = .failure(error) }
                } else {
                    outcome = .success(false)
                }
                untail(time, token: token)
                return outcome
            }
            tail(time, token: token, Task { _ = await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() } })
            let outcome = await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() }
            return try outcome.get()
        }
        if withdrawingIDs.contains(id) { droppedSignals[id] = signalledAt ?? .now }
        guard !withdrawingIDs.contains(id),
              signalledAt.map({ $0 >= max(handler.attached, time.sourceDeclaredAt ?? handler.attached) }) ?? true else { return false }
        let wake = signalledAt.map { $0 > handler.attached } == true ? "change" : nil
        await enqueueSource(time, wake: wake, handler: handler).value
        return true
    }

    static func fireEvidence(at: Date, wake: String) -> JSONValue {
        .object(["at": .string(NativeTimestampFormat.fractionalUTCOffset(at)), "wake": .string(wake)])
    }

    private func enqueueSource(_ time: Time, wake: String?, handler: Handler, owed: Date? = nil) -> Task<Void, Never> {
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
            var outcome: Result<Void, any Error> = .failure(CancellationError())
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
                do { try await handler.deliver(current, owed ?? at); outcome = .success(()) }
                catch { outcome = .failure(error) }
            } else if !Task.isCancelled, let times = loaded,
                      times[id].map({ !$0.isPending || !$0.isSourceDriven || $0.payload?.objectValue?["made"] != made }) ?? true {
                outcome = .success(())
            }
            if let owed {
                switch outcome {
                case .success: accepted(time, owed)
                case .failure(let error): unaccepted(time, owed, error)
                }
            }
            if sourceTails[id] == deliveryID { sourceTails[id] = nil }
            delivered(deliveryID)
        }
        sourceTails[id] = deliveryID
        deliveries?[deliveryID] = task
        return task
    }

    package func answered(_ delivered: Time, failing words: String?) throws {
        var times = try read()
        guard var time = times[delivered.id], time.declarationStamp == delivered.declarationStamp, time.failure?.words != words else { return }
        time.answered(failing: words)
        times[time.id] = time
        try save(times)
    }

    public func revise(_ id: String, _ change: @Sendable (Time) throws -> JSONValue?) throws -> Bool {
        var times = try read()
        guard var time = times[id], time.isPending, let payload = try change(time) else { return false }
        time.payload = payload
        times[id] = time
        try save(times)
        return true
    }

    func revise(_ delivered: Time, sourceDeadline deadline: Date?, _ change: @Sendable (Time) throws -> JSONValue?) async throws {
        var times = try read()
        guard var time = times[delivered.id], time.isPending, time.isSourceDriven, !withdrawingIDs.contains(delivered.id),
              time.declarationStamp == delivered.declarationStamp else { return }
        let payload = try change(time)
        let moved = time.sourceDeadline != deadline
        guard payload != nil || moved else { return }
        if let payload { time.payload = payload }
        time.sourceDeadline = deadline
        times[time.id] = time
        try save(times)
        if moved { await fire() }
    }

    func setSourceDeadline(_ deadline: Date?, for delivered: Time, ifUnchanged: Bool = false) async throws {
        var times = try read()
        guard var time = times[delivered.id], time.isPending, time.isSourceDriven, !withdrawingIDs.contains(delivered.id),
              time.payload?.objectValue?["made"] == delivered.payload?.objectValue?["made"],
              time.sourceDeadline != deadline, !ifUnchanged || time.sourceDeadline == delivered.sourceDeadline else { return }
        time.sourceDeadline = deadline
        times[time.id] = time
        try save(times)
        await fire()
    }
    public func withdraw(_ id: String) async throws {
        _ = try await withdraw(id, joining: false, when: { _ in true })
    }

    func withdraw(_ id: String, joining: Bool = true, when eligible: @Sendable (Time) -> Bool) async throws -> Bool {
        let outcome: Result<Bool, Error>
        do { outcome = .success(try await withdrawing(id, joining: joining, when: eligible)) } catch { outcome = .failure(error) }
        if !withdrawingIDs.contains(id), let at = droppedSignals.removeValue(forKey: id), (try? outcome.get()) != true {
            _ = try? await deliverNow(id, signalledAt: at, when: { $0.isSourceDriven })
        }
        return try outcome.get()
    }

    private func withdrawing(_ id: String, joining: Bool, when eligible: @Sendable (Time) -> Bool) async throws -> Bool {
        var times = try read()
        guard var time = times[id], time.isPending || time.owed != nil, eligible(time) else { return false }
        let isSourceDriven = time.isSourceDriven
        let marks = isSourceDriven || joining
        if marks {
            guard withdrawingIDs.insert(id).inserted else { return false }
        }
        defer { if marks { withdrawingIDs.remove(id) } }
        if isSourceDriven, let tail = sourceTails[id], let task = deliveries?[tail] {
            task.cancel()
            await task.value
            times = try read()
            guard let current = times[id], current.isPending, eligible(current) else { return false }
            time = current
        } else if joining, let key = Self.tailKey(time), let tail = owedTails[key]?.task {
            let suffix = "#" + (time.declarationStamp ?? "")
            for (offer, task) in offers where offer.hasPrefix(id + "@") && offer.hasSuffix(suffix) { task.cancel() }
            tail.cancel()
            await tail.value
            times = try read()
            guard let current = times[id], current.isPending || current.owed != nil, eligible(current) else { return false }
            time = current
        }
        let hadSourceDeadline = time.sourceDeadline != nil
        time.cancel()
        times[id] = time
        try save(times)
        if !isSourceDriven || hadSourceDeadline { await fire() }
        return true
    }

    public func times(owner: String) throws -> [Time] {
        try read().values.filter { $0.owner == owner && $0.isPending }.sorted { $0.next < $1.next }
    }

    func occupied(owners: Set<String>, ids: [String]? = nil) throws -> [Time] {
        let times = try read()
        func matches(_ time: Time) -> Bool { owners.contains(time.owner) && (time.isPending || time.owed != nil) }
        if let ids { return ids.compactMap { times[$0] }.filter(matches) }
        var groups: [String: [Time]] = [:]
        for time in times.values where matches(time) { groups[time.owner, default: []].append(time) }
        return owners.sorted().flatMap { (groups[$0] ?? []).sorted { $0.next < $1.next } }
    }

    func hasDeliveredOneShot(_ declaration: Time) throws -> Bool {
        guard let saved = try read()[declaration.id], saved.sharesDeliveryHistory(with: declaration),
              !saved.isSourceDriven, saved.rhythm == nil, saved.ended == true else { return false }
        return saved.delivered == declaration.next && saved.cancelled != true && !saved.accepted(declaration.next)
    }

    private func nextOccurrence(_ rhythm: JSONValue, for time: Time, after date: Date, zone: TimeZone,
                                spacing: (@Sendable () throws -> TimeInterval)?, keeping candidate: Date? = nil) throws -> Date {
        guard case .object(let fields) = rhythm,
              SchedulerJobNormalizer.rhythmKinds.contains(SchedulerJobNormalizer.scheduleType(fields)) else {
            throw TriggerSchedulerError.persistenceFailure("Clock time \(time.id) has an invalid recurring rhythm.")
        }
        let kind = SchedulerJobNormalizer.scheduleType(fields)
        guard let spacing, ["cron", "every"].contains(kind) else { return try Self.nextOccurrence(fields, after: date, zone: zone) }
        if kind == "every" {
            let next = try Self.nextOccurrence(fields, after: date, zone: zone, intervalFloor: spacing())
            if let candidate, candidate >= next { return candidate }
            return next
        }
        let floor = try date.addingTimeInterval(spacing())
        if let candidate, candidate > date, candidate >= floor { return candidate }
        return try Self.nextOccurrence(fields, after: Date(timeIntervalSince1970: floor.timeIntervalSince1970.nextDown), zone: zone)
    }

    package static func nextOccurrence(_ fields: [String: JSONValue], after date: Date, zone: TimeZone,
                                       intervalFloor: TimeInterval? = nil) throws -> Date {
        try SchedulerJobNormalizer.checkedNextOccurrence(fields, after: date, zone: zone, intervalFloor: intervalFloor)
    }

    package func recheckSpacing() async {
        let now = Date()
        guard loaded?.values.contains(where: { time in
            time.isPending && (time.deliveryDate ?? .distantFuture) <= now && handlers[time.owner]?.spacing != nil
        }) == true else { return }
        await fire()
    }

    private func handles(_ owner: String) -> Bool {
        owner == MyQueue.clockOwner ? queueWake != nil : handlers[owner] != nil
    }

    private func fire() async {
        guard deliveries != nil else { return }
        let now = Date()
        let zone = TimeZone.current
        var times: [String: Time]
        do { times = try read(in: zone) } catch {
            ModuleLog.app("[clock] the saved times could not be read: %@", error.localizedDescription)
            return
        }
        let unconsumed = times
        var due: [Time] = []
        var stopped: Set<String> = []
        for var time in times.values.sorted(by: { ($0.deliveryDate ?? .distantFuture) < ($1.deliveryDate ?? .distantFuture) }) {
            guard time.isPending, let at = time.deliveryDate, at <= now, !withdrawingIDs.contains(time.id),
                  handles(time.owner) else { continue }
            let pending = time
            if time.isSourceDriven {
                time.sourceDeadline = nil
                time.owe(at)
                times[time.id] = time
                due.append(pending)
                continue
            }
            do {
                if let rhythm = time.rhythm {
                    time.advance(to: try nextOccurrence(rhythm, for: time, after: now, zone: zone, spacing: handlers[time.owner]?.spacing), in: zone)
                } else {
                    time.ended = true
                }
            } catch {
                ModuleLog.app("[clock] %@'s next occurrence cannot be calculated: %@", time.id, error.localizedDescription)
                stopped.insert(time.id)
                continue
            }
            due.append(pending)
            time.delivered = pending.next
            time.owe(pending.next)
            times[time.id] = time
        }
        if !due.isEmpty {
            do { try save(times) } catch {
                arm(unconsumed, excluding: stopped.union(due.map(\.id)), retry: now.addingTimeInterval(60))
                ModuleLog.app("[clock] the due times could not be saved: %@", error.localizedDescription)
                return
            }
        }
        arm(times, excluding: stopped)
        if due.contains(where: { $0.owner == MyQueue.clockOwner }) { await queueWake?() }
    }

    private static let redeclare = "Use schedule.create to redeclare the watch or scan. Use queue.add for a new intention, check-in or reminder."

    private func arm(_ times: [String: Time], excluding failed: Set<String>, retry: Date? = nil) {
        deadline?.cancel()
        guard let earliest = (times.values.filter({
            $0.isPending && handles($0.owner) && !failed.contains($0.id) && !withdrawingIDs.contains($0.id)
        }).compactMap(\.deliveryDate) + [retry].compactMap { $0 }).min()
        else { deadline = nil; return }
        let delay = min(max(0, earliest.timeIntervalSinceNow), 31_536_000)
        deadline = Task { [weak self] in
            do { if delay > 0 { try await Task.sleep(for: .seconds(delay)) } }
            catch { return }
            guard !Task.isCancelled else { return }
            await self?.fire()
        }
    }

    private func observeClockChanges() {
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                object: UserDefaults.standard, queue: nil) { [weak self] _ in
            Task { await self?.recheckSpacing() }
        })
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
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
        return try resolveZone(Self.readSavedTimes(at: url), in: zone)
    }

    package static func readSavedTimes(at url: URL) throws -> [String: Time] {
        do { return try decodeSavedTimes(Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return [:] }
    }

    package static func decodeSavedTimes(_ data: Data?) throws -> [String: Time] {
        guard let data else { return [:] }
        let times = try JSONDecoder().decode([Time].self, from: data)
        var keyed: [String: Time] = [:]
        for time in times {
            guard keyed[time.id] == nil else {
                throw TriggerSchedulerError.persistenceFailure("The clock contains duplicate identity \(time.id). " + redeclare)
            }
            keyed[time.id] = time
        }
        return keyed
    }

    private func resolveZone(_ times: [String: Time], in zone: TimeZone) throws -> [String: Time] {
        let resolved: [String: Time]
        do { resolved = try Self.resolvingZone(times, in: zone) } catch {
            deadline?.cancel()
            throw error
        }
        if resolved != times {
            do { try save(resolved) } catch {
                let now = Date()
                arm(resolved, excluding: Set(resolved.values.filter { ($0.deliveryDate ?? .distantFuture) <= now }.map(\.id)),
                    retry: now.addingTimeInterval(60))
                throw error
            }
        } else { loaded = resolved }
        loadedZone = zone
        return resolved
    }

    private static func resolvingZone(_ times: [String: Time], in zone: TimeZone) throws -> [String: Time] {
        var resolved = times
        for id in times.keys { try resolved[id]?.resolve(in: zone) }
        return resolved
    }

    private func checkedSavedTimes(in zone: TimeZone) throws -> [String: Time] {
        let times = try Self.readSavedTimes(at: url)
        _ = try Self.resolvingZone(times, in: zone)
        return times
    }

    private func save(_ times: [String: Time], replacingDamaged: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try CredentialFileLock.withLock(url) {
            if !replacingDamaged { _ = try checkedSavedTimes(in: .current) }
            let bytes = try encoder.encode(times.values.sorted { $0.id < $1.id })
            try DurableFiles.writeDataAtomicDurable(bytes, to: url, replacingDamaged: replacingDamaged)
        }
        loaded = times
        offer(times)
    }
}
