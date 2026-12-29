import Foundation
import MindCore
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `BotRunner.swift` | Helper admission, accounting, automatic reporting and shared validation of answer, coverage and verdict |

public typealias BotRunnerSession = @Sendable (BotDefinition, String, Turn, BotRunScope, BotRunOptions) async throws -> BotTurnReply

public struct BotRunScope: Sendable {
    public let ancestry: Set<UUID>
    public init(ancestry: Set<UUID> = []) { self.ancestry = ancestry }
    public func entering(_ id: UUID) -> BotRunScope { .init(ancestry: ancestry.union([id])) }
}

struct BotJobReport {
    let judges: Bool
    let compares: Bool
    private(set) var reply: String?
    private(set) var coverageGap: String?
    private(set) var conditionMet: Bool?
    private(set) var changed: String?
    private var hasCoverage = false
    private var hasVerdict = false

    init(judges: Bool, compares: Bool) {
        self.judges = judges
        self.compares = compares
    }

    static func requested(by message: String) -> BotJobReport? {
        [(false, false), (false, true), (true, false), (true, true)].lazy
            .map { BotJobReport(judges: $0.0, compares: $0.1) }.first { message.hasSuffix($0.request) }
    }

    var missing: String {
        [reply == nil ? "answer" : nil, !hasCoverage ? "coverage" : nil, judges && !hasVerdict ? "verdict" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    var request: String {
        var fields: [String] = []
        var guidance: [String] = []
        if !hasCoverage {
            fields.append(#""coverage_gap":null"#)
            guidance.append("coverage_gap must be a short reason for missing or uncertain coverage, null only if complete.")
        }
        if judges && !hasVerdict {
            fields.append(#""condition_met":null"#)
            guidance.append("condition_met must be true, false or null if unknown.")
        }
        if compares && changed == nil { fields.append(#""changed":"what changed or stayed the same""#) }
        if reply == nil { fields.append(#""reply":"your result in the assigned format""#) }
        return "Return only JSON {" + fields.joined(separator: ",") + "}. " + guidance.joined(separator: " ")
    }

    mutating func accept(_ text: String) -> Bool {
        guard let fields = try? JSONValue.parse(Data(text.utf8)).objectValue else { return false }
        if reply == nil {
            guard case .string(let answer)? = fields["reply"],
                  !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            reply = answer
        }
        if changed == nil, case .string(let summary)? = fields["changed"] { changed = summary }
        if !hasCoverage {
            switch fields["coverage_gap"] {
            case .null?: hasCoverage = true
            case .string(let reason)?:
                let gap = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                if !gap.isEmpty { coverageGap = gap; hasCoverage = true }
            default: break
            }
        }
        if judges && !hasVerdict {
            switch fields["condition_met"] {
            case .null?: hasVerdict = true
            case .bool(let met)?: conditionMet = met; hasVerdict = true
            default: break
            }
        }
        return hasCoverage && (!judges || hasVerdict)
    }
}

public struct BotRunOptions: Sendable {
    public let conditionSessionID: String?
    var reportSessionID: String?
    let savedAdmission: ModelAdmission?
    var tokenBudget: TurnTokenBudget?
    var lastObservation = ""
    public init(conditionSessionID: String? = nil, savedAdmission: ModelAdmission? = nil) {
        self.conditionSessionID = conditionSessionID
        self.reportSessionID = conditionSessionID
        self.savedAdmission = savedAdmission
    }
}

public struct BotTurnReply: Sendable {
    public var reply: String
    public var artifacts: [BotArtifact]
    public var status: BotRunStatus
    public var detail: String?
    public var model: String?
    public var approvalID: String?
    public var conditionMet: Bool?
    var coverageGap: String?
    var change: String?
    public init(reply: String, artifacts: [BotArtifact] = [], status: BotRunStatus = .completed,
                detail: String? = nil, model: String? = nil, approvalID: String? = nil, conditionMet: Bool? = nil) {
        self.reply = reply; self.artifacts = artifacts; self.status = status; self.detail = detail
        self.model = model; self.approvalID = approvalID
        self.conditionMet = conditionMet
    }
}

public enum BotRunnerError: Error, CustomStringConvertible {
    case notPermitted, dailySpendLimit
    case cannotRun(String)
    public var description: String {
        switch self {
        case .notPermitted: return "This action is not permitted."
        case .dailySpendLimit: return "Stopped at the daily token ceiling."
        case .cannotRun(let problem): return problem
        }
    }
}

extension BotDefinition {
    public mutating func followProviders() {
        modelPinned = false
        provider = nil; model = nil; reasoningEffort = nil; fast = nil
    }

    public var needsModelChoice: Bool { modelChoiceProblem != nil }

    public var modelChoiceProblem: String? {
        guard modelPinned == true else { return nil }
        let route = provider?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effort = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if route.isEmpty { return "Choose the account this runs on." }
        if id.isEmpty { return "Choose a model on that account." }
        if effort.isEmpty { return "Choose a Think level for that model." }
        return nil
    }

    public func modelSelection(currentModel: String? = nil) -> String {
        if modelPinned == true {
            "pinned: \(model ?? "unavailable")"
        } else {
            "follows Providers (\(currentModel.flatMap { $0.isEmpty ? nil : $0 } ?? "unavailable"))"
        }
    }
}

public actor BotRunner {
    private let queue: BotRunQueue
    private let shelf: ShelfStore
    private let session: BotRunnerSession
    public typealias ProviderCheck = @Sendable (BotDefinition) async -> String?
    private let providerCheck: ProviderCheck
    private let dataRoot: URL

    public init(dataRoot: URL, session: @escaping BotRunnerSession, providerCheck: @escaping ProviderCheck) {
        self.dataRoot = dataRoot
        queue = BotRunQueue(dataRoot: dataRoot)
        shelf = ShelfStore(dataRoot: dataRoot)
        self.providerCheck = providerCheck
        self.session = session
    }

    @discardableResult
    public func run(bot id: UUID, requestID: UUID? = nil, scheduled: UUID? = nil, parent: Turn?, scope: BotRunScope,
                    holdUnattended: @Sendable (BotDefinition) async -> String? = { _ in nil }) async throws -> ShelfEntry? {
        let claimed: BotRunQueue.ClaimedRun
        do {
            claimed = try await queue.claimWhenAvailable(bot: id, requestID: requestID, scheduled: scheduled, scope: scope,
                                                         waiting: parent?.enclosingCall)
        }
        catch BotRunAdmissionError.paused { return nil }
        defer { queue.finish(bot: id) }
        let bot = claimed.bot
        let observes = scheduled != nil && requestID == nil && parent == nil
        let hold: String?
        let last: ShelfEntry?
        let reservedAt: Date?
        do {
            hold = await holdUnattended(bot)
            last = hold == nil && observes ? try shelf.lastGood(bot: id, assignment: bot.briefVersion) : nil
            reservedAt = hold == nil ? try await prepare(bot, requestID: claimed.runID,
                automatic: observes || claimed.provenance != nil) : nil
        } catch {
            throw retireRefusal(claimed, cause: error)
        }
        if let hold {
            try queue.retireUnstartedClaim(bot: id, requestID: claimed.runID, detail: hold, held: true)
            return nil
        }
        let woke = claimed.context.map { "\n\nWhat woke \(bot.name):\n" + $0 } ?? ""
        let privateBrief = observes || claimed.provenance != nil ? bot.briefAgentWhen : nil
        let condition = privateBrief == "always" ? nil : (privateBrief ?? bot.notificationCondition)
        let rule = condition?.trimmingCharacters(in: .whitespacesAndNewlines)
        let judgesCondition = rule?.isEmpty == false
        let reports = observes || claimed.provenance != nil || bot.hasAutomaticWork || judgesCondition
        var message = "Do your standing job in this turn without calling or waiting on your own Run control." + woke
        if reports {
            if privateBrief == "always" {
                message += "\nThe app sends your report privately to the agent."
            } else if let rule, judgesCondition {
                let recipient = privateBrief == nil ? "the user" : "the agent privately"
                message += "\nThe app notifies \(recipient) on a match or uncertainty. Judge this condition.\n\(rule)"
            }
            message += "\nFinish after all calls return. " + BotJobReport(judges: judgesCondition, compares: last != nil).request
        }
        var turn = helperTurn(bot, parent: parent, message: message, run: claimed.runID, sources: claimed.steeringSources)
        turn.botEventProvenance = claimed.provenance
        if let ceiling = claimed.fileAccessCeiling { turn.fileAccessCeiling = ceiling }
        return try await perform(bot, message: message, requestID: claimed.runID,
            turn: turn, scope: scope.entering(id), reservedAt: reservedAt, judgesCondition: judgesCondition, reports: reports,
            observes: observes, last: last)
    }

    private static func observation(_ last: ShelfEntry) -> String {
        let seen = last.actualReply.count > 4_000 ? String(last.actualReply.prefix(4_000)) + "\n[cut at 4,000 characters]" : last.actualReply
        return """
            Your last good observation, run \(last.id.uuidString), covering \(NativeTimestampFormat.local(last.coverageStart)) to \
            \(NativeTimestampFormat.local(last.coverageEnd)):
            \(seen)
            """
    }

    public func ask(bot id: UUID, question: String, parent: Turn?, scope: BotRunScope) async throws -> ShelfEntry {
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StandingBotsError.invalidValue("question is empty")
        }
        let claimed = try await queue.claimWhenAvailable(bot: id, requestID: nil, manual: true, scope: scope, waiting: parent?.enclosingCall)
        let bot = claimed.bot
        defer { queue.finish(bot: id) }
        let reservedAt: Date?
        do { reservedAt = try await prepare(bot, requestID: claimed.runID) }
        catch { throw retireRefusal(claimed, cause: error) }
        let turn = helperTurn(bot, parent: parent, message: question, run: claimed.runID)
        let entry = try await perform(bot, message: question, requestID: claimed.runID,
            turn: turn, scope: scope.entering(id), reservedAt: reservedAt, asked: true)
        if let parent, let held = parent.peerSteering {
            for source in entry.sources ?? [] { held.mark(dataRoot: parent.dataRoot, peer: source) }
        }
        return entry
    }

    public func resume(bot saved: BotDefinition, message: String, parent: Turn?, scope: BotRunScope,
                       savedAdmission: ModelAdmission? = nil,
                       holdUnattended: @Sendable (BotDefinition) async -> Bool) async throws -> ShelfEntry {
        let claimed = try await queue.claimWhenAvailable(bot: saved.id, requestID: nil, scope: scope, waiting: parent?.enclosingCall)
        let bot = claimed.bot
        defer { queue.finish(bot: saved.id) }
        let report = BotJobReport.requested(by: message)
        let reservedAt: Date?
        let checked: ModelAdmission?
        let paused: ShelfEntry?
        let last: ShelfEntry?
        do {
            paused = try parent.flatMap { UUID(uuidString: $0.run) }.flatMap { try shelf.recorded($0) }
            last = report?.compares == true ? try shelf.lastGood(bot: bot.id, assignment: bot.briefVersion) : nil
            guard bot.authored == saved.authored, !bot.paused, !(await holdUnattended(bot)) else { throw BotRunnerError.notPermitted }
            try Task.checkCancellation()
            checked = try savedAdmission.map { try ProviderRouter(dataRoot: dataRoot).requireAdmittedRoute($0) }
            reservedAt = try await prepare(bot, requestID: claimed.runID, resuming: checked != nil)
        } catch { throw retireRefusal(claimed, cause: error) }
        let turn = helperTurn(bot, parent: parent, message: message, run: claimed.runID)
        return try await perform(bot, message: message, requestID: claimed.runID,
            turn: turn, scope: scope.entering(bot.id), reservedAt: reservedAt,
            judgesCondition: report?.judges == true, reports: report != nil, savedAdmission: checked,
            observes: paused?.scheduled == true, briefs: paused?.agentBrief != nil, last: last)
    }

    private func helperTurn(_ bot: BotDefinition, parent: Turn?, message: String, run: UUID, sources: [String] = []) -> Turn {
        var turn = (parent?.derived() ?? Turn(dataRoot: dataRoot)).with(\.session, bot.sessionID).with(\.run, run.uuidString)
        let inherited = parent.map { PeerDataTaint.carried(turn: $0).sources } ?? []
        let steering = PeerDataTaint(dataRoot: turn.dataRoot, restoring: inherited + sources)
        steering.keep(line: message)
        turn.peerSteering = steering
        turn.afterTurnOrigin = nil
        turn.messageAttribution = MessageAttribution(.body, relay: .init(surface: "bot"))
        turn.origin?.elevatedPeerSources = nil
        return turn
    }

    private func retireRefusal(_ claimed: BotRunQueue.ClaimedRun, cause: Error) -> Error {
        do {
            try queue.retireUnstartedClaim(bot: claimed.bot.id, requestID: claimed.runID, detail: String(describing: cause))
            return cause
        }
        catch {
            return BotRunnerError.cannotRun("""
                Request \(claimed.runID) did not execute: \(cause). Its refused claim could not be retired: \(error). Repair that exact \
                claim before requesting more work.
                """)
        }
    }

    private func prepare(_ bot: BotDefinition, requestID: UUID, automatic: Bool = false, resuming: Bool = false) async throws -> Date? {
        try Task.checkCancellation()
        if !resuming {
            if let problem = bot.modelChoiceProblem { throw BotRunnerError.cannotRun(problem) }
            if let problem = await providerCheck(bot) { throw BotRunnerError.cannotRun(problem) }
        }
        if automatic, let hold = bot.automaticHold { throw BotRunnerError.cannotRun(hold) }
        let reservedAt = try bot.dailyTokenCeiling.map { ceiling in
            let now = Date()
            try queue.reserveDailySpend(tokens: bot.budget.tokens, bot: bot.id, ceiling: ceiling, at: now)
            return now
        }
        try queue.admitExecution(bot: bot.id, requestID: requestID)
        return reservedAt
    }

    private static func ended(_ error: Error) -> BotTurnReply {
        BotTurnReply(reply: "", status: error is CancellationError ? .stopped : error is BotRunnerError ? .interrupted : .failed,
            detail: String(describing: error))
    }

    private func perform(_ bot: BotDefinition, message: String, requestID: UUID,
                         turn: Turn, scope: BotRunScope, reservedAt: Date?, asked: Bool = false,
                         judgesCondition: Bool = false, reports: Bool = false,
                         savedAdmission: ModelAdmission? = nil, observes: Bool = false,
                         briefs: Bool = false, last: ShelfEntry? = nil) async throws -> ShelfEntry {
        let start = Date()
        let clock = ContinuousClock.now
        var outcome: BotTurnReply
        let session = self.session, queue = self.queue
        let budget = TurnTokenBudget(tokens: bot.budget.tokens)
        var runOptions = BotRunOptions(conditionSessionID: judgesCondition ? bot.sessionID : nil, savedAdmission: savedAdmission)
        if reports { runOptions.reportSessionID = bot.sessionID }
        runOptions.tokenBudget = budget
        runOptions.lastObservation = last.map(Self.observation) ?? ""
        let options = runOptions
        let body = TurnBodyLifetime<BotTurnReply>()
        do {
            outcome = try await CallBound.run(name: "\(bot.name)'s run", declared: nil, deadlines: OperationDeadlines(),
                enclosing: turn.enclosingCall) { _, watch in
                try await body.run {
                    queue.running(bot: bot.id, on: watch)
                    return try await session(bot, message, turn.with(\.enclosingCall, watch), scope, options)
                }
            }
        } catch { outcome = Self.ended(error) }
        if case let settled? = await body.finish(), outcome.status == .stopped {
            switch settled {
            case .success(let reply): outcome = reply
            case .failure(let error): outcome = Self.ended(error)
            }
        }
        let usage = await budget.settledUsage()
        if let reservedAt, usage.reported > budget.allowance {
            do {
                try queue.recordDailyOverage(tokens: usage.reported - budget.allowance, bot: bot.id, at: reservedAt)
            } catch {
                outcome.status = .failed
                let problem = "The run ended, but its daily token usage could not be saved: \(error.localizedDescription)"
                outcome.detail = [outcome.detail, problem].compactMap { $0 }.joined(separator: "\n")
            }
        }
        if judgesCondition, outcome.status != .completed { outcome.conditionMet = nil }
        if judgesCondition, outcome.conditionMet == nil {
            let problem = "Couldn't tell whether the notification condition was met. The requested notification remains due with this uncertainty."
            outcome.detail = [outcome.detail, problem].compactMap { $0 }.joined(separator: "\n")
        }
        let elapsed = clock.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let health: ShelfRunHealth
        switch outcome.status {
        case .completed:
            let empty = outcome.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            health = empty || outcome.coverageGap != nil ? .partial : .ok
        case .failed: health = .failed
        case .stopped, .interrupted, .waitingForApproval, .waitingOnPerson: health = .partial
        }
        var uncertainties = outcome.detail.map { [$0] } ?? []
        if let gap = outcome.coverageGap { uncertainties.append(gap) }
        var changed = ""
        if let last {
            if health == .ok, let change = outcome.change {
                changed = BotHeadline.make(from: change, cap: 1_000)
            }
            if changed.isEmpty {
                uncertainties.append(health == .ok
                    ? "This run did not say what changed since run \(last.id.uuidString), its last good observation."
                    : "This run is incomplete; run \(last.id.uuidString) stays the last good observation.")
            }
        }
        var entry = ShelfEntry(id: requestID, botId: bot.id, briefVersion: bot.briefVersion,
            runAt: start, coverageStart: last.map { min($0.coverageEnd, start) } ?? start, coverageEnd: start,
            headline: BotHeadline.make(from: outcome.reply), findings: outcome.reply, changedSinceLastGood: changed,
            uncertainties: uncertainties,
            runHealth: health,
            spend: ShelfSpend(tokens: usage.measured, seconds: max(0, seconds)))
        entry.artifacts = outcome.artifacts
        entry.status = outcome.status
        entry.statusDetail = outcome.detail
        entry.sessionID = bot.sessionID
        entry.model = outcome.model ?? bot.model
        entry.approvalID = outcome.approvalID
        let carried = Array(Set(PeerDataTaint.carried(turn: turn).sources)).sorted()
        if !carried.isEmpty { entry.sources = carried }
        if asked { entry.asked = true }
        if observes { entry.scheduled = true }
        if reports, outcome.status == .completed { entry.coverageComplete = health == .ok }
        if outcome.status == .completed, !asked {
            do {
                let earlier = try shelf.coverageGap(bot: bot.id, assignment: bot.briefVersion)
                entry.placeCoverage(after: earlier.gap, unread: earlier.unread, reason: outcome.coverageGap)
            } catch {
                entry.placeCoverage(after: nil, unread: true, reason: outcome.coverageGap)
                nativeLog("Helper %@'s earlier checks could not be read, so how long its coverage has been incomplete is not known: %@",
                    bot.id.uuidString, error.localizedDescription)
            }
        }
        if (observes || briefs || turn.botEventProvenance != nil), let rule = bot.briefAgentWhen {
            entry.agentBrief = .init(name: bot.name, access: turn.fileAccessCeiling)
            entry.conditionMet = health == .ok ? (rule == "always" ? true : outcome.conditionMet) : nil
        } else if judgesCondition {
            entry.conditionMet = outcome.conditionMet
            entry.conditionNotificationTitle = "\(bot.name): \(bot.notificationCondition ?? "")"
        }
        try shelf.append(entry)
        return entry
    }
}
