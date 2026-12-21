import Synchronization
import Foundation
import Darwin
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `BotRunQueue.swift` | `BotRunQueue`; `enqueue`, `presence`, `refusal`: commit claim/refusal before removal; a waiting event run holds up to 20 events from its sender by event id, once each, after reconciling an abandoned claim, and counts the rest; daily reservations |

public struct BotRunReceipt: Sendable, Equatable {
    public let runID: UUID
    public let accepted: Bool
    public let reason: String
    public var joined = false
}

public enum BotRunOrigin: String, Codable, Sendable {
    case manual, event
}

public struct BotEventProvenance: Codable, Equatable, Sendable {
    public let source: BotEventSource?
    public let verifiedChatID: String?
    public let verifiedUserID: String?

    public init(source: BotEventSource?, verifiedChatID: String? = nil, verifiedUserID: String? = nil) {
        self.source = source
        self.verifiedChatID = verifiedChatID
        self.verifiedUserID = verifiedUserID
    }

}

public enum BotRunAdmissionError: String, Error {
    case paused, alreadyRunning = "already_running"
}

public struct BotRunQueue: Sendable {
    public struct DidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = NSURL
        public let root: URL?
    }
    public static let alreadyExecutingWords = """
        This helper is executing its standing job now. Complete the work and return its result in this turn; do not queue or \
        wait on your own Run control.
        """
    private let disk: StandingBotsDisk
    private let dataRoot: URL
    private var path: URL { disk.root.appendingPathComponent("run-queue.json") }

    struct QueuedRequest: Codable, Equatable {
        var runID: UUID
        var context: String? = nil
        var origin: BotRunOrigin
        var steeringSources: [String]?
        var fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling?
        var provenance: BotEventProvenance? = nil
        var eventID: String? = nil
        var joined: [HeldEvent]? = nil
        var unheld: Int? = nil
        var isEvent: Bool { origin == .event }
        var heldContext: String? {
            let unheldWords = unheld.map {
                ["\($0) more matching events arrived while this run waited and were not held; a run holds at most \(BotRunQueue.heldEvents)."]
            } ?? []
            let held = [context].compactMap { $0 } + (joined ?? []).map(\.context) + unheldWords
            return held.isEmpty ? nil : held.joined(separator: "\n\n")
        }
        func holds(event id: String) -> Bool { eventID == id || (joined ?? []).contains { $0.id == id } }
    }
    struct HeldEvent: Codable, Equatable {
        let id: String
        let context: String
    }
    static let heldEvents = 20
    private static let admission = Mutex(Admission())

    private struct Claim: Codable {
        let requestID: UUID
        let briefVersion: Int
        let admittedAt: Date
        var executionAdmittedAt: Date? = nil
        var agentBrief: ShelfEntry.AgentBrief?
        var sources: [String]?
    }

    private func claimRecord(_ id: UUID) -> URL {
        disk.root.appendingPathComponent(id.uuidString).appendingPathComponent("run-claim.json")
    }

    private func reconcileClaim(_ id: UUID, requests: inout [UUID: QueuedRequest]) throws {
        let path = claimRecord(id)
        guard let claim = try disk.read(Claim.self, at: path) else { return }
        if try refusalUnlocked(bot: id, requestID: claim.requestID) != nil {
            try FileManager.default.removeItem(at: path)
            return
        }
        let shelf = ShelfStore(dataRoot: dataRoot)
        let settled = try shelf.rawEntryLocked(claim.requestID)
        if let settled, settled.botId != id { throw StandingBotsError.corruptStore("helper claim/result identity") }
        if settled == nil, claim.executionAdmittedAt == nil {
            try recordRefusal(bot: id, requestID: claim.requestID, detail: "The request was interrupted before execution. No helper turn ran.")
        } else if settled == nil {
            let detail = "Helper admission ended without a settled result. Effects are unknown; do not replay the request."
            var entry = ShelfEntry(id: claim.requestID, botId: id, briefVersion: claim.briefVersion,
                runAt: claim.admittedAt, coverageStart: claim.admittedAt, coverageEnd: claim.admittedAt,
                headline: "Interrupted helper request", findings: "", changedSinceLastGood: "",
                uncertainties: [detail], runHealth: .partial, spend: ShelfSpend(tokens: nil, seconds: 0))
            entry.status = .interrupted
            entry.agentBrief = claim.agentBrief
            entry.sources = claim.sources
            entry.statusDetail = detail
            entry.sessionID = BotDefinition.sessionID(for: id)
            try shelf.appendLocked(entry)
        }
        if requests[id]?.runID == claim.requestID {
            requests.removeValue(forKey: id)
            try disk.write(requests, at: self.path)
        }
        try FileManager.default.removeItem(at: path)
    }

    private struct Admission {
        var active: [String: [UUID: (descriptor: Int32, done: ScopedWaiter, watch: TurnDeadline?)]] = [:]
    }

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot.standardizedFileURL
        disk = StandingBotsDisk(dataRoot: self.dataRoot)
    }

    private var rootKey: String { dataRoot.resolvingSymlinksInPath().path }

    public func enqueue(bot id: UUID, context: String? = nil,
                        origin: BotRunOrigin = .manual,
                        provenance: BotEventProvenance? = nil, eventID: String? = nil, steeringSources: [String],
                        fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling? = nil, scope: BotRunScope) throws -> BotRunReceipt {
        guard !scope.ancestry.contains(id) else {
            throw StandingBotsError.invalidValue(Self.alreadyExecutingWords)
        }
        let receipt: BotRunReceipt = try Self.admission.withLock { admission in
            try disk.locked {
                let bot = try disk.definition(id).definition
                guard bot.deleted != true else { throw StandingBotsError.notFound(id) }
                var requests = try readRequests()
                if origin == .manual, admission.active[rootKey]?[id] != nil {
                    guard let claim = try disk.read(Claim.self, at: claimRecord(id)) else {
                        throw StandingBotsError.corruptStore("exact bot run claim unavailable")
                    }
                    return BotRunReceipt(runID: claim.requestID, accepted: false, reason: BotRunAdmissionError.alreadyRunning.rawValue)
                }
                let text = (context?.isEmpty ?? true) ? nil : context
                if origin == .event {
                    if let hold = bot.automaticHold {
                        return BotRunReceipt(runID: UUID(), accepted: false, reason: hold)
                    }
                    try reconcileAbandoned(id, requests: &requests)
                }
                if var existing = requests[id] {
                    guard origin == .event else {
                        return BotRunReceipt(runID: existing.runID, accepted: false, reason: BotRunAdmissionError.alreadyRunning.rawValue)
                    }
                    guard existing.isEvent else {
                        return BotRunReceipt(runID: existing.runID, accepted: false, reason: """
                            A run that no event started is already waiting for this helper; this event was not held.
                            """)
                    }
                    guard let text, let eventID else {
                        return BotRunReceipt(runID: existing.runID, accepted: false, reason: BotRunAdmissionError.alreadyRunning.rawValue)
                    }
                    guard existing.provenance == provenance, (existing.steeringSources ?? []) == steeringSources,
                          existing.fileAccessCeiling == fileAccessCeiling else {
                        return BotRunReceipt(runID: existing.runID, accepted: false, reason: """
                            A run for another sender's events is already waiting for this helper; this event was not held.
                            """)
                    }
                    if existing.holds(event: eventID) {
                        return BotRunReceipt(runID: existing.runID, accepted: false, reason: "joined", joined: true)
                    }
                    let room = (existing.joined?.count ?? 0) + 1 < Self.heldEvents
                    if room { existing.joined = (existing.joined ?? []) + [HeldEvent(id: eventID, context: text)] }
                    else { existing.unheld = (existing.unheld ?? 0) + 1 }
                    requests[id] = existing
                    try disk.write(requests, at: path)
                    return room
                        ? BotRunReceipt(runID: existing.runID, accepted: false, reason: "joined", joined: true)
                        : BotRunReceipt(runID: existing.runID, accepted: false, reason: """
                            The run waiting for this helper already holds \(Self.heldEvents) events; this one was not held, and that run \
                            is told how many were not.
                            """)
                }
                let runID = UUID()
                requests[id] = QueuedRequest(runID: runID, context: text, origin: origin, steeringSources: steeringSources,
                    fileAccessCeiling: fileAccessCeiling, provenance: provenance, eventID: eventID)
                try disk.write(requests, at: path)
                return BotRunReceipt(runID: runID, accepted: true, reason: "queued")
            }
        }
        if receipt.accepted { NotificationCenter.default.post(Self.DidChange(root: dataRoot), subject: dataRoot as NSURL) }
        return receipt
    }

    private func readRequests() throws -> [UUID: QueuedRequest] {
        let saved = try disk.read([UUID: QueuedRequest].self, at: path) ?? [:]
        return try saved.filter { try refusalUnlocked(bot: $0.key, requestID: $0.value.runID) == nil }
    }

    func pending() throws -> [UUID: QueuedRequest] {
        try disk.locked {
            var requests = try readRequests()
            for directory in try disk.files(at: disk.root, extension: "") {
                guard let id = UUID(uuidString: directory.lastPathComponent) else { continue }
                try reconcileAbandoned(id, requests: &requests)
            }
            return requests
        }
    }

    private func reconcileAbandoned(_ id: UUID, requests: inout [UUID: QueuedRequest]) throws {
        guard try disk.bytes(at: claimRecord(id)) != nil else { return }
        let lock = disk.root.appendingPathComponent(id.uuidString).appendingPathComponent("run.lock")
        try disk.validatePath(lock)
        let fd = open(lock.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw StandingBotsError.corruptStore("bot run claim unavailable") }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { try reconcileClaim(id, requests: &requests) }
        else if errno != EWOULDBLOCK { throw StandingBotsError.corruptStore("bot run claim unavailable") }
    }

    public func activeOrQueuedIDs(locked: Bool = true) throws -> Set<UUID> {
        let ids = try activeAndQueuedIDs(locked: locked)
        return ids.active.union(ids.queued)
    }

    public func activeAndQueuedIDs(locked: Bool = true) throws -> (active: Set<UUID>, queued: Set<UUID>) {
        try Self.admission.withLock { admission in
            let queued = locked ? try pending() : try readRequests()
            return (Set(admission.active[rootKey]?.keys.map { $0 } ?? []), Set(queued.keys))
        }
    }

    public func shelfRuns() throws -> (active: Set<UUID>, queued: Set<UUID>, started: [UUID: Date], issues: [UUID: String]) {
        try Self.admission.withLock { admission in
            let queued = try pending()
            let active = Set(admission.active[rootKey]?.keys.map { $0 } ?? [])
            var started: [UUID: Date] = [:]
            var issues: [UUID: String] = [:]
            for id in active {
                do {
                    guard let claim = try disk.read(Claim.self, at: claimRecord(id)) else {
                        throw StandingBotsError.corruptStore("active helper start evidence unavailable")
                    }
                    started[id] = claim.admittedAt
                } catch {
                    issues[id] = "This helper's start record is unavailable: \(error). Preserve and repair its run-claim.json."
                }
            }
            return (active, Set(queued.keys), started, issues)
        }
    }

    public enum RequestPresence: Sendable { case queued, running, absent }

    func admitExecution(bot id: UUID, requestID: UUID) throws {
        try disk.locked {
            guard var claim = try disk.read(Claim.self, at: claimRecord(id)), claim.requestID == requestID else {
                throw StandingBotsError.corruptStore("exact helper execution claim unavailable")
            }
            claim.executionAdmittedAt = Date()
            try disk.write(claim, at: claimRecord(id))
        }
    }

    public func presence(bot id: UUID, requestID: UUID) throws -> RequestPresence {
        try Self.admission.withLock { _ in
            return try disk.locked {
                var requests = try readRequests()
                let claim = disk.root.appendingPathComponent(id.uuidString).appendingPathComponent("run.lock")
                try disk.validatePath(claim)
                let fd = open(claim.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                if fd < 0 {
                    if errno == ENOENT { return requests[id]?.runID == requestID ? .queued : .absent }
                    throw StandingBotsError.corruptStore("bot run claim unavailable")
                }
                defer { close(fd) }
                if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                    try reconcileClaim(id, requests: &requests)
                    return requests[id]?.runID == requestID ? .queued : .absent
                }
                if errno == EWOULDBLOCK {
                    if let saved = try disk.read(Claim.self, at: claimRecord(id)), saved.requestID == requestID {
                        return .running
                    }
                    return requests[id]?.runID == requestID ? .queued : .absent
                }
                throw StandingBotsError.corruptStore("bot run claim unavailable")
            }
        }
    }

    func rejectPending(bot: UUID, requestID: UUID, detail: String, held: Bool = false) throws {
        try disk.locked {
            var requests = try readRequests()
            if requests[bot]?.runID == requestID {
                try recordRefusal(bot: bot, requestID: requestID, detail: detail, held: held)
                requests.removeValue(forKey: bot)
                try disk.write(requests, at: path)
            }
        }
    }

    struct ClaimedRun {
        let runID: UUID
        let bot: BotDefinition
        let context: String?
        let provenance: BotEventProvenance?
        let steeringSources: [String]
        let fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling?
    }

    func claim(bot id: UUID, requestID: UUID?, manual: Bool = false, scheduled: UUID? = nil) throws -> ClaimedRun {
        let run = try admit(bot: id, runID: requestID, manual: manual, scheduled: scheduled)
        NotificationCenter.default.post(Self.DidChange(root: dataRoot), subject: dataRoot as NSURL)
        return run
    }

    func claimWhenAvailable(bot id: UUID, requestID: UUID?, manual: Bool = false, scheduled: UUID? = nil, scope: BotRunScope,
                            waiting: TurnDeadline? = nil) async throws -> ClaimedRun {
        guard !scope.ancestry.contains(id) else { throw BotRunAdmissionError.alreadyRunning }
        while true {
            try Task.checkCancellation()
            do { return try claim(bot: id, requestID: requestID, manual: manual, scheduled: scheduled) }
            catch BotRunAdmissionError.alreadyRunning {
                guard scope.ancestry.isEmpty else {
                    throw StandingBotsError.invalidValue("""
                        This helper is already running. A running helper cannot wait for another active helper; continue without waiting.
                        """)
                }
                guard let waiter = Self.admission.withLock({ $0.active[rootKey]?[id]?.done }) else {
                    try Task.checkCancellation()
                    return try claim(bot: id, requestID: requestID, manual: manual, scheduled: scheduled)
                }
                if let waiting { await waiting.watching(runLife(id)) { await waiter.park() } } else { await waiter.park() }
            }
        }
    }

    func running(bot id: UUID, on watch: TurnDeadline?) {
        Self.admission.withLock { $0.active[rootKey]?[id]?.watch = watch }
    }

    private func runLife(_ id: UUID) -> CallLife {
        let root = rootKey
        return CallLife(what: "the run this helper is already doing") {
            guard let entry = Self.admission.withLock({ $0.active[root]?[id] }) else { return .alive }
            guard let run = entry.watch else { return .unknown }
            if run.quietFor < CallBound.quietSeconds { return .alive }
            let answers = await withTaskGroup(of: CallLife.Answer.self) { group in
                for life in run.livesBelow() { group.addTask { await life.alive() } }
                var all: [CallLife.Answer] = []
                for await answer in group { all.append(answer) }
                return all
            }
            if answers.contains(where: { if case .alive = $0 { true } else { false } }) { return .alive }
            for case .waitingOnPerson(let words) in answers { return .waitingOnPerson(words) }
            return .unknown
        }
    }

    private func admit(bot id: UUID, runID: UUID?, manual: Bool = false, scheduled: UUID? = nil) throws -> ClaimedRun {
        try Self.admission.withLock { admission in
            return try disk.locked {
                var requests = try readRequests()
                guard admission.active[rootKey]?[id] == nil,
                      requests[id] == nil || manual || requests[id]?.runID == runID else {
                    throw BotRunAdmissionError.alreadyRunning
                }
                let claimPath = disk.root.appendingPathComponent(id.uuidString).appendingPathComponent("run.lock")
                try disk.validatePath(claimPath)
                try FileManager.default.createDirectory(at: claimPath.deletingLastPathComponent(), withIntermediateDirectories: true)
                let descriptor = open(claimPath.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
                guard descriptor >= 0 else { throw StandingBotsError.corruptStore("bot run claim unavailable") }
                var retained = false
                defer { if !retained { close(descriptor) } }
                guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                    if errno == EWOULDBLOCK { throw BotRunAdmissionError.alreadyRunning }
                    throw StandingBotsError.corruptStore("bot run claim unavailable")
                }
                try reconcileClaim(id, requests: &requests)
                let bot = try disk.definition(id).definition
                var context: String? = nil
                var provenance: BotEventProvenance? = nil
                var steeringSources: [String] = []
                var fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling?
                let admittedID = runID ?? scheduled ?? UUID()
                if let runID {
                    guard let request = requests[id], request.runID == runID else { throw BotRunAdmissionError.alreadyRunning }
                    context = request.heldContext
                    steeringSources = request.steeringSources ?? []
                    fileAccessCeiling = request.fileAccessCeiling
                    if request.isEvent {
                        provenance = request.provenance ?? BotEventProvenance(source: nil)
                    }
                }
                guard !bot.paused || runID != nil || manual else { throw BotRunAdmissionError.paused }
                guard bot.deleted != true else {
                    try recordRefusal(bot: id, requestID: admittedID, detail: "The helper was deleted before execution. No helper turn ran.")
                    if runID != nil {
                        requests.removeValue(forKey: id)
                        try disk.write(requests, at: path)
                    }
                    throw StandingBotsError.notFound(id)
                }
                let metadata = Data("\(getpid()) \(Date().timeIntervalSince1970)\n".utf8)
                guard ftruncate(descriptor, 0) == 0,
                      unsafe metadata.withUnsafeBytes({ unsafe Darwin.write(descriptor, $0.baseAddress, $0.count) }) == metadata.count else {
                    throw StandingBotsError.corruptStore("bot run claim metadata unavailable")
                }
                var claim = Claim(requestID: admittedID, briefVersion: bot.briefVersion, admittedAt: Date())
                if bot.briefAgentWhen != nil, scheduled != nil || provenance != nil {
                    claim.agentBrief = .init(name: bot.name, access: fileAccessCeiling ?? .init())
                    claim.sources = steeringSources.isEmpty ? nil : steeringSources
                }
                try disk.write(claim, at: claimRecord(id))
                if runID != nil {
                    requests.removeValue(forKey: id)
                    try disk.write(requests, at: path)
                }
                admission.active[rootKey, default: [:]][id] = (descriptor, ScopedWaiter(), nil)
                retained = true
                return ClaimedRun(runID: admittedID, bot: bot, context: context, provenance: provenance,
                    steeringSources: steeringSources, fileAccessCeiling: fileAccessCeiling)
            }
        }
    }

    func retireUnstartedClaim(bot id: UUID, requestID: UUID, detail: String, held: Bool = false) throws {
        try disk.locked {
            guard let claim = try disk.read(Claim.self, at: claimRecord(id)), claim.requestID == requestID else {
                throw StandingBotsError.corruptStore("exact refused helper claim unavailable: \(requestID)")
            }
            try recordRefusal(bot: id, requestID: requestID, detail: detail, held: held)
            try FileManager.default.removeItem(at: claimRecord(id))
        }
    }

    struct Refusal: Codable {
        let botID: UUID
        let requestID: UUID
        let detail: String
        let held: Bool?
    }
    private func refusalPath(bot: UUID, requestID: UUID) -> URL {
        disk.root.appendingPathComponent(bot.uuidString).appendingPathComponent("refused")
            .appendingPathComponent(requestID.uuidString + ".json")
    }
    private func recordRefusal(bot: UUID, requestID: UUID, detail: String, held: Bool = false) throws {
        try disk.write(Refusal(botID: bot, requestID: requestID, detail: detail, held: held), at: refusalPath(bot: bot, requestID: requestID))
    }
    func refusalUnlocked(bot: UUID, requestID: UUID) throws -> Refusal? {
        guard let row = try disk.read(Refusal.self, at: refusalPath(bot: bot, requestID: requestID)) else { return nil }
        guard row.botID == bot, row.requestID == requestID else { throw StandingBotsError.corruptStore("refused helper request identity") }
        return row
    }

    func holds(bot id: UUID, requestID: UUID) throws -> Bool {
        try disk.locked {
            if try refusalUnlocked(bot: id, requestID: requestID) != nil { return true }
            if try disk.read(Claim.self, at: claimRecord(id))?.requestID == requestID { return true }
            return try ShelfStore(dataRoot: dataRoot).rawEntryLocked(requestID) != nil
        }
    }

    public func refusal(bot: UUID, requestID: UUID) throws -> String? {
        try disk.locked { try refusalUnlocked(bot: bot, requestID: requestID)?.detail }
    }

    func finish(bot id: UUID) {
        Self.admission.withLock { admission in
            let execution = admission.active[rootKey]?.removeValue(forKey: id)
            if let execution { close(execution.descriptor) }
            if admission.active[rootKey]?.isEmpty == true {
                admission.active.removeValue(forKey: rootKey)
            }
            execution?.done.resume()
        }
        NotificationCenter.default.post(Self.DidChange(root: dataRoot), subject: dataRoot as NSURL)
    }

    func reserveDailySpend(tokens: Int, bot: UUID, ceiling: Int, at now: Date = Date()) throws {
        try addDailySpend(tokens: tokens, bot: bot, ceiling: ceiling, at: now)
    }

    func recordDailyOverage(tokens: Int, bot: UUID, at reservedAt: Date) throws {
        try addDailySpend(tokens: tokens, bot: bot, ceiling: nil, at: reservedAt)
    }

    private func addDailySpend(tokens: Int, bot: UUID, ceiling: Int?, at now: Date) throws {
        struct Spend: Codable { var day: Int; var tokens: Int }
        try disk.locked {
            let path = disk.root.appendingPathComponent(bot.uuidString).appendingPathComponent("daily-spend.json")
            guard let day = Int(exactly: floor(now.timeIntervalSince1970 / 86_400)) else {
                throw StandingBotsError.corruptStore("daily spend date")
            }
            let saved = try disk.read(Spend.self, at: path)
            if let saved, saved.tokens < 0 {
                throw StandingBotsError.corruptStore("daily spend")
            }
            var spend = saved ?? Spend(day: day, tokens: 0)
            if day > spend.day { spend = Spend(day: day, tokens: 0) }
            if let ceiling {
                let remaining = ceiling.subtractingReportingOverflow(spend.tokens)
                guard tokens > 0, !remaining.overflow, tokens <= remaining.partialValue else { throw BotRunnerError.dailySpendLimit }
            }
            let total = spend.tokens.addingReportingOverflow(tokens)
            spend.tokens = total.overflow ? Int.max : total.partialValue
            try disk.write(spend, at: path)
        }
    }
}
