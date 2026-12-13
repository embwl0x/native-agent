import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `BotRunnerScheduler.swift` | `BotRunnerScheduler`: helper cadences, occurrences accepted by claim or missed run, queued runs |

public actor BotRunnerScheduler {
    static let clockOwner = "helper"
    private static let spacing: @Sendable () throws -> TimeInterval = { try BotRunLimits.checkedMinimumInterval() }

    private let dataRoot: URL
    private let disk: StandingBotsDisk
    private let definitions: BotDefinitionStore
    nonisolated let runner: BotRunner
    private let providerCheck: BotRunner.ProviderCheck
    private let queue: BotRunQueue
    private let unattendedRefusal: @Sendable () async -> JSONValue?
    private var inFlight: [UUID: Task<Bool, Never>] = [:]
    private var attached = false
    private var observer: Task<Void, Never>?
    private var closed = false
    private var lastUnattendedHold: [UUID: (reason: BotMissedRun.Reason, detail: String?)] = [:]

    public init(
        dataRoot: URL,
        providerCheck: @escaping BotRunner.ProviderCheck,
        session: @escaping BotRunnerSession,
        unattendedRefusal: @escaping @Sendable () async -> JSONValue? = { nil }
    ) {
        self.dataRoot = dataRoot
        self.unattendedRefusal = unattendedRefusal
        disk = StandingBotsDisk(dataRoot: dataRoot)
        definitions = BotDefinitionStore(dataRoot: dataRoot)
        self.providerCheck = providerCheck
        runner = BotRunner(dataRoot: dataRoot, session: session, providerCheck: providerCheck)
        queue = BotRunQueue(dataRoot: dataRoot)
    }

    nonisolated func makeRunner(session: @escaping BotRunnerSession) -> BotRunner {
        BotRunner(dataRoot: dataRoot, session: session, providerCheck: providerCheck)
    }

    private var missedPath: URL { disk.root.appendingPathComponent("missed-runs.json") }

    public struct BotSchedule: Sendable {
        public let dates: [UUID: Date]
        public let missed: [UUID: BotMissedRun]
        public let unattended: Bool
    }

    public func effectiveSchedule() async throws -> BotSchedule {
        let unattended = await unattendedRefusal() == nil
        let bots = try definitions.list()
        let times = try await OneClock.at(dataRoot).times(owner: Self.clockOwner)
        let dates = bots.compactMap { bot -> (UUID, Date)? in
            guard unattended, !bot.paused, inFlight[bot.id] == nil, let time = times.first(where: { $0.id == Self.timeID(bot.id) }) else { return nil }
            return (bot.id, time.next)
        }
        let missed = try disk.locked { try disk.read([String: BotMissedRun].self, at: missedPath) ?? [:] }
        return BotSchedule(dates: Dictionary(dates, uniquingKeysWith: { first, _ in first }),
                           missed: Dictionary(missed.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } },
                                              uniquingKeysWith: { first, _ in first }),
                           unattended: unattended)
    }

    static func timeID(_ id: UUID) -> String { clockOwner + ":" + id.uuidString }

    private static func rhythm(_ cadence: BotCadence) -> JSONValue? {
        switch cadence {
        case .cron(let expression): return .object(StandingBotsDisk.cronFields(expression))
        case .interval(let seconds): return .object(StandingBotsDisk.intervalFields(seconds))
        case .manual: return nil
        }
    }

    public func attach() async {
        guard !attached, !closed else { return }
        attached = true
        let changes = NotificationCenter.default.invalidations(for: BotRunQueue.DidChange.self)
        observer = Task.detached { [weak self] in
            for await _ in changes { await self?.changed() }
        }
        await declareTimes()
        guard !closed else { return }
        await OneClock.at(dataRoot).handle(Self.clockOwner, attached: .now, spacing: Self.spacing) { [weak self] time, occurrence in
            guard let self else { throw CancellationError() }
            try await self.deliver(time, occurrence: occurrence)
        }
        guard !closed else { return }
        await runRequests()
    }

    private func changed() async {
        guard !closed else { return }
        await declareTimes()
        await OneClock.at(dataRoot).recheckSpacing()
        await runRequests()
    }

    public func shutdown() async {
        closed = true
        observer?.cancel()
        await OneClock.at(dataRoot).release(Self.clockOwner)
        let runs = Array(inFlight.values)
        for run in runs { run.cancel() }
        await observer?.value
        observer = nil
        for run in runs { _ = await run.value }
    }


    private func declareTimes() async {
        let clock = OneClock.at(dataRoot)
        do {
            let bots = try definitions.list()
            let declared = try await clock.times(owner: Self.clockOwner)
            var wanted: Set<String> = []
            for bot in bots where !bot.paused && bot.deleted != true && bot.cadence != .manual {
                let id = Self.timeID(bot.id)
                wanted.insert(id)
                let revision = JSONValue.double(bot.updatedAt.timeIntervalSince1970)
                let rhythm = Self.rhythm(bot.cadence)
                do {
                    var time: OneClock.Time
                    if let previous = declared.first(where: { $0.id == id }), previous.payload?.objectValue?["revision"] == revision {
                        if previous.rhythm == rhythm { continue }
                        time = previous
                        time.rhythm = rhythm
                    } else {
                        let zone = TimeZone.current
                        let next = try StandingBotsDisk.nextOccurrence(bot, after: Date(), zone: zone)
                        time = .init(id: id, rhythm: rhythm, next: next, zone: zone, payload: .object(["revision": revision]))
                    }
                    try await clock.declare(time, spacing: Self.spacing)
                } catch {
                    try recordMissed(bot.id, due: Date(), reason: .blocked, detail: "Its clock declaration failed: \(error)")
                }
            }
            for time in declared where !wanted.contains(time.id) { try await clock.withdraw(time.id) }
            await RepairOwed.settle(dataRoot, operation: "helper:declarations",
                                   evidence: .init(source: "clock", id: Self.clockOwner)).value
        } catch {
            await failed(operation: "helper:declarations", error: error)
        }
    }

    private func deliver(_ time: OneClock.Time, occurrence due: Date) async throws {
        guard let id = UUID(uuidString: String(time.id.dropFirst(Self.clockOwner.count + 1))) else {
            await failed(operation: "helper:occurrence:" + time.id,
                         error: StandingBotsError.corruptStore("Invalid helper clock identity \(time.id)"))
            return
        }
        let run = StableHash.sha256UUID(utf8: time.id + "@" + String(due.timeIntervalSince1970))
        guard let bot = try definitions.list().first(where: { $0.id == id }), !bot.paused, bot.deleted != true, bot.cadence != .manual else {
            await declareTimes()
            return
        }
        if try recorded(id, due: due, run: run) { return }
        if let hold = await unattendedHold() {
            return try recordMissed(id, due: due, reason: hold.reason, detail: hold.detail)
        }
        guard inFlight[id] == nil else {
            return try recordMissed(id, due: due, reason: .notRun, detail: "its previous run was still working")
        }
        guard !closed else { throw CancellationError() }
        lastUnattendedHold.removeValue(forKey: id)
        let task = Task { () -> Bool in
            defer { self.finished(id) }
            do {
                let holdUnattended: @Sendable (BotDefinition) async -> String? = { claimed in
                    await self.holdScheduledRun(bot: id, paused: claimed.paused)
                }
                if try await runner.run(bot: id, scheduled: run, parent: nil, scope: BotRunScope(), holdUnattended: holdUnattended) != nil {
                    try self.completed(id)
                } else if let held = lastUnattendedHold[id] {
                    try recordMissed(id, due: due, reason: held.reason, detail: held.detail)
                } else {
                    try recordMissed(id, due: due, reason: .notRun)
                }
                return true
            } catch { return await rejected(id, due: due, error: error) }
        }
        inFlight[id] = task
        if await task.value { return }
        guard try recorded(id, due: due, run: run) else { throw CancellationError() }
    }

    private func recorded(_ id: UUID, due: Date, run: UUID) throws -> Bool {
        let missed = try disk.locked { try disk.read([String: BotMissedRun].self, at: missedPath) ?? [:] }
        if missed[id.uuidString]?.dueAt == due { return true }
        return try queue.holds(bot: id, requestID: run)
    }

    private func runRequests() async {
        do {
            let bots = try definitions.list()
            for (id, request) in try queue.pending() where inFlight[id] == nil {
                let requestID = request.runID
                guard bots.contains(where: { $0.id == id }) else {
                    try queue.rejectPending(bot: id, requestID: requestID,
                        detail: "This helper is deleted or unavailable in the checked definition list. No helper turn ran.")
                    continue
                }
                if request.isEvent {
                    let hold = await unattendedHold()
                    let paused = try definitions.get(id).paused
                    if hold != nil || paused {
                        let detail = hold?.detail ?? "The helper is paused"
                        try queue.rejectPending(bot: id, requestID: requestID, detail: detail, held: true)
                        continue
                    }
                }
                guard !closed, inFlight[id] == nil else { continue }
                let isEvent = request.isEvent
                let holdUnattended: @Sendable (BotDefinition) async -> String? = { claimed in
                    guard isEvent else { return nil }
                    return await self.holdUnattendedRun(paused: claimed.paused)?.detail
                }
                inFlight[id] = Task {
                    defer { self.finished(id) }
                    do {
                        if try await runner.run(bot: id, requestID: requestID, parent: nil, scope: BotRunScope(), holdUnattended: holdUnattended) != nil {
                            try self.completed(id)
                        }
                        return true
                    } catch { return await rejected(id, due: Date(), error: error) }
                }
            }
            await RepairOwed.settle(dataRoot, operation: "helper:requests",
                                   evidence: .init(source: "helper-queue", id: disk.root.appendingPathComponent("run-queue.json").path)).value
        } catch {
            await failed(operation: "helper:requests", error: error)
        }
    }


    private func holdScheduledRun(bot id: UUID, paused: Bool) async -> String? {
        guard let hold = await holdUnattendedRun(paused: paused) else { return nil }
        lastUnattendedHold[id] = hold
        return hold.detail
    }

    private func holdUnattendedRun(paused: Bool) async -> (reason: BotMissedRun.Reason, detail: String)? {
        let hold = await unattendedHold()
        guard Task.isCancelled || hold != nil || paused else { return nil }
        let detail = Task.isCancelled ? "Background work stopped" : (hold?.detail ?? "The helper is paused")
        return (hold?.reason ?? .notRun, detail)
    }

    private func unattendedHold() async -> (reason: BotMissedRun.Reason, detail: String)? {
        guard let refusal = await unattendedRefusal() else { return nil }
        let fields = refusal.objectValue
        let reason: BotMissedRun.Reason = fields?["reason"] == .string(PermissionLaw.unattendedAutonomyOff) ? .autonomyOff : .notRun
        return (reason, fields?["detail"]?.stringValue ?? "Unattended work was refused")
    }

    private func completed(_ id: UUID) throws {
        try disk.locked {
            var missed = try disk.read([String: BotMissedRun].self, at: missedPath) ?? [:]
            guard missed[id.uuidString]?.reason == .blocked else { return }
            missed.removeValue(forKey: id.uuidString)
            try disk.write(missed, at: missedPath)
        }
    }

    private func recordMissed(_ id: UUID, due: Date, reason: BotMissedRun.Reason, detail: String? = nil) throws {
        try disk.locked {
            var missed = try disk.read([String: BotMissedRun].self, at: missedPath) ?? [:]
            let record = BotMissedRun(dueAt: due, reason: reason, detail: detail)
            guard missed[id.uuidString] != record else { return }
            missed[id.uuidString] = record
            try disk.write(missed, at: missedPath)
        }
    }

    private func rejected(_ id: UUID, due: Date, error: Error) async -> Bool {
        guard !(error is CancellationError) else { return false }
        do {
            switch error {
            case is BotRunAdmissionError: try recordMissed(id, due: due, reason: .queueBusy)
            case BotRunnerError.cannotRun(let problem): try recordMissed(id, due: due, reason: .blocked, detail: problem)
            case BotRunnerError.dailySpendLimit: try recordMissed(id, due: due, reason: .overBudget)
            default: try recordMissed(id, due: due, reason: .blocked, detail: String(describing: error))
            }
            await RepairOwed.settle(dataRoot, operation: "helper:outcome:" + id.uuidString,
                                   evidence: .init(source: "helper-missed", id: id.uuidString)).value
            return true
        } catch let recordingError {
            await failed(operation: "helper:outcome:" + id.uuidString,
                         error: StandingBotsError.corruptStore("Could not record \(error): \(recordingError)"))
            return false
        }
    }

    private func failed(operation: String, error: any Error) async {
        await RepairOwed.owe(dataRoot, id: operation, kind: .run, operation: operation, owner: disk.root.path,
                             words: "The helper scheduler could not complete \(operation): \(error.localizedDescription)",
                             lever: "Repair the helper definitions, queue or missed-runs.json in \(disk.root.path), then reopen NativeAgent.").value
    }

    private func finished(_ id: UUID) {
        inFlight.removeValue(forKey: id)
        lastUnattendedHold.removeValue(forKey: id)
        let root = disk.root.deletingLastPathComponent()
        NotificationCenter.default.post(BotRunQueue.DidChange(root: root), subject: root as NSURL)
    }
}
