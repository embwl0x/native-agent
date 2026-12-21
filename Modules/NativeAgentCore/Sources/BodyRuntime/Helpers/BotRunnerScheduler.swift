import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `BotRunnerScheduler.swift` | Helper cadence, admission, missed checks and direct handoff of saved private reports |

public actor BotRunnerScheduler {
    static let clockOwner = "helper"
    private static let spacing: @Sendable () throws -> TimeInterval = { try BotRunLimits.checkedMinimumInterval() }

    private let dataRoot: URL
    private let disk: StandingBotsDisk
    private let definitions: BotDefinitionStore
    nonisolated let runner: BotRunner
    private let providerCheck: BotRunner.ProviderCheck
    private let queue: BotRunQueue
    private let attention: @Sendable () -> AttentionRouter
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
        attention: @escaping @Sendable () -> AttentionRouter,
        unattendedRefusal: @escaping @Sendable () async -> JSONValue? = { nil }
    ) {
        self.dataRoot = dataRoot
        self.attention = attention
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
            guard unattended, bot.automaticHold == nil, inFlight[bot.id] == nil,
                  let time = times.first(where: { $0.id == Self.timeID(bot.id) }),
                  bot.automaticUntil.map({ time.next < $0 }) ?? true else { return nil }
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
            for bot in bots where bot.automaticHold == nil && bot.deleted != true && bot.cadence != .manual {
                let id = Self.timeID(bot.id)
                wanted.insert(id)
                let rhythm = Self.rhythm(bot.cadence)
                if declared.contains(where: { $0.id == id && $0.rhythm == rhythm }) { continue }
                do {
                    let zone = TimeZone.current
                    let next = try StandingBotsDisk.nextOccurrence(bot, after: Date(), zone: zone)
                    try await clock.declare(.init(id: id, rhythm: rhythm, next: next, zone: zone), spacing: Self.spacing)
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
        guard let bot = try definitions.list().first(where: { $0.id == id }), bot.deleted != true, bot.cadence != .manual, !bot.paused else {
            await declareTimes()
            return
        }
        let ended = bot.scheduleEnded
        if ended {
            if let until = bot.automaticUntil, due < until, try !recorded(id, due: due, run: run) {
                try recordMissed(id, due: due, reason: .notRun, detail: "automatic runs ended before this check could start")
            }
            await declareTimes()
        } else {
            try await scheduledRun(id, due: due, run: run)
        }
        guard bot.briefAgentWhen != nil,
              let gap = try disk.locked({ try disk.read([String: BotMissedRun].self, at: missedPath)?[id.uuidString] }),
              gap.dueAt == due, gap.reason != .autonomyOff, !closed, await unattendedHold() == nil else { return }
        let current = try definitions.get(id)
        guard ended || current.automaticHold == nil, current.deleted != true, current.briefAgentWhen != nil else { return }
        let owner = "bot:" + id.uuidString
        let name = TurnSecretRedactor.redactDisplayText(String(bot.name.prefix(60)))
        let words = "Private helper \(name) missed its \(ISO8601DateFormatter().string(from: due)) check (\(gap.reason.words))."
        try await Attention.postChecked(Happening(.returned, subject: owner, door: owner, words: words,
            once: "helper-missed:" + run.uuidString), dataRoot: dataRoot)
    }

    private func scheduledRun(_ id: UUID, due: Date, run: UUID) async throws {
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
                    await self.holdScheduledRun(claimed)
                }
                if let entry = try await runner.run(bot: id, scheduled: run, parent: nil, scope: BotRunScope(),
                        holdUnattended: holdUnattended) {
                    try await completed(entry)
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
                    let helper = try definitions.get(id)
                    if let detail = hold?.detail ?? helper.automaticHold {
                        try queue.rejectPending(bot: id, requestID: requestID, detail: detail, held: true)
                        continue
                    }
                }
                guard !closed, inFlight[id] == nil else { continue }
                let isEvent = request.isEvent
                let holdUnattended: @Sendable (BotDefinition) async -> String? = { claimed in
                    guard isEvent else { return nil }
                    return await self.holdUnattendedRun(claimed)?.detail
                }
                inFlight[id] = Task {
                    defer { self.finished(id) }
                    do {
                        if let entry = try await runner.run(bot: id, requestID: requestID, parent: nil, scope: BotRunScope(),
                                holdUnattended: holdUnattended) {
                            try await completed(entry)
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


    private func holdScheduledRun(_ bot: BotDefinition) async -> String? {
        guard let hold = await holdUnattendedRun(bot) else { return nil }
        lastUnattendedHold[bot.id] = hold
        return hold.detail
    }

    private func holdUnattendedRun(_ bot: BotDefinition) async -> (reason: BotMissedRun.Reason, detail: String)? {
        let hold = await unattendedHold()
        if Task.isCancelled { return (.notRun, "Background work stopped") }
        return hold ?? bot.automaticHold.map { (.notRun, $0) }
    }

    private func unattendedHold() async -> (reason: BotMissedRun.Reason, detail: String)? {
        guard let refusal = await unattendedRefusal() else { return nil }
        let fields = refusal.objectValue
        let reason: BotMissedRun.Reason = fields?["reason"] == .string(PermissionLaw.unattendedAutonomyOff) ? .autonomyOff : .notRun
        return (reason, fields?["detail"]?.stringValue ?? "Unattended work was refused")
    }

    private func completed(_ entry: ShelfEntry) async throws {
        if entry.agentBrief != nil, entry.conditionMet != false {
            do { try await attention().deliverBrief(entry.id, from: ShelfStore(dataRoot: dataRoot)) }
            catch { nativeLog("Private helper report remains pending: %@", error.localizedDescription) }
        }
        let id = entry.botId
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
