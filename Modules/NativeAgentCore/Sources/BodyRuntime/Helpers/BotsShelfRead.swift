import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `BotsShelfRead.swift` | `BotRunnerScheduler.BotSchedule` drives shared shelf, Desk and phone classification |

public struct DeskMissedBot: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let line: String
    public let dueAt: Date

    static func load(timing: BotRunnerScheduler.BotSchedule) -> [DeskMissedBot] {
        let missed = timing.missed
        guard !missed.isEmpty else { return [] }
        return timing.definitions.compactMap { bot in
            guard bot.cadence != .manual, let run = missed[bot.id] else { return nil }
            return DeskMissedBot(id: bot.id, name: bot.name,
                                 line: "Missed · \(run.words).", dueAt: run.dueAt)
        }.sorted { $0.dueAt > $1.dueAt }
    }
}

public struct DeskTimedBot: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let line: String
    public let nextRun: Date?

    static func load(timing: BotRunnerScheduler.BotSchedule) -> [DeskTimedBot] {
        return timing.definitions.filter { $0.automaticHold == nil && $0.cadence != .manual }.map { bot in
            DeskTimedBot(id: bot.id, name: bot.name, line: bot.scheduleWords + ".", nextRun: timing.dates[bot.id])
        }
    }
}

public enum BotsShelfUnattended {
    public static let pageLine = """
        Scheduled and event runs are off. Run once still works \u{2014} turn on \u{201C}Let me work unattended\u{201D} in \
        Trust, or choose Full Mac.
        """
    public static let cardLine = "Won\u{2019}t run on its own: unattended work is off"
}

public struct BotsShelfRecord: Identifiable, Equatable, Sendable {
    public var definition: BotDefinition
    public var entries: [ShelfEntry]
    public var nextRun: Date?
    public var missed: BotMissedRun?
    public var lastEvent: BotEventRecord? = nil
    public var wakeReadIssue: String? = nil
    public var unattendedAllowed: Bool = true
    public var choice: ProviderTurnChoice? = nil
    public var running = false
    public var queued = false
    public var startedAt: Date? = nil
    public var modelChoiceIssue: String? = nil
    public var runReadIssue: String? = nil
    public enum Status: String, Sendable {
        case running = "Running", queued = "Queued", paused = "Paused", new = "New"
        case needsModelChoice = "Choose a model"
        case waitingForApproval = "Waiting for approval", waitingOnPerson = "Waiting on you"
        case partlyChecked = "Partly checked"
        case failed = "Failed", stopped = "Stopped", interrupted = "Interrupted", ready = "Ready"
    }
    public var status: Status { status(using: standing) }
    private func status(using summary: @autoclosure () -> HelperStanding) -> Status {
        if running { return .running }
        if queued { return .queued }
        if needsModelChoice { return .needsModelChoice }
        if definition.paused { return .paused }
        guard let told = summary().told else { return .new }
        switch told.runtimeStatus {
        case .waitingForApproval: return .waitingForApproval
        case .waitingOnPerson: return .waitingOnPerson
        case .failed: return .failed
        case .stopped: return .stopped
        case .interrupted: return .interrupted
        case .completed: return told.completedWithIncompleteCoverage ? .partlyChecked : .ready
        }
    }
    public var statusWord: String { statusWord(using: standing) }
    func statusWord(using summary: @autoclosure () -> HelperStanding) -> String {
        let current = status(using: summary())
        if definition.scheduleEnded, [.ready, .new, .paused].contains(current) { return "On demand" }
        return current.rawValue
    }
    public var needsYou: Bool { [.waitingOnPerson, .waitingForApproval, .needsModelChoice].contains(status) }
    public var sortedEntries: [ShelfEntry] { entries.sorted { $0.runAt > $1.runAt } }
    public var standing: HelperStanding { HelperStanding(entries, assignment: definition.briefVersion) }
    public var id: UUID { definition.id }
    public var needsModelChoice: Bool { definition.needsModelChoice || modelChoiceIssue != nil }
    public static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = UserLocale.current
        formatter.setLocalizedDateFormatFromTemplate("MMMdjm")
        formatter.timeZone = TimeZone.autoupdatingCurrent
        return formatter.string(from: date)
    }
    public var wakeLine: String? {
        guard !definition.scheduleEnded, let trigger = definition.eventTrigger else { return nil }
        var line = "Wakes on: " + trigger.label + (definition.automaticUntil.map { " until " + Self.shortDate($0) } ?? "")
        if let event = lastEvent {
            let when = Self.shortDate(event.at)
            if let wakeReadIssue { return line + " · Last event \(when) outcome unavailable. " + wakeReadIssue }
            switch event.outcome {
            case .queued: line += " · Last event \(when) · " + event.summary
            case .held: line += " · Last event \(when) held: " + (event.detail ?? "Autonomy is off")
            case .notRun: line += " · Last event \(when) not run: " + (event.detail ?? "reason not recorded")
            }
        } else {
            line += " · No event yet"
        }
        return line
    }
    public var runsWithUnattendedOff: Bool { !definition.hasAutomaticWork }
    public var scheduleLine: String {
        if needsModelChoice { return "Choose a model" }
        if definition.scheduleEnded { return "Automatic runs ended · Available on demand" }
        if definition.paused { return "Paused" }
        if !unattendedAllowed, !runsWithUnattendedOff { return BotsShelfUnattended.cardLine }
        if let wakeLine { return wakeLine }
        if case .manual = definition.cadence { return "Manual" }
        if let nextRun { return "\(cadence) · Next \(Self.shortDate(nextRun))" }
        if definition.automaticUntil != nil { return "\(cadence) · No further start scheduled" }
        return "\(cadence) · Not scheduled yet"
    }
    public var cadence: String { definition.scheduleWords }
    public static func health(_ health: ShelfRunHealth) -> String {
        switch health {
        case .ok: "Checked · findings available"
        case .nothingNew: "Checked, nothing new"
        case .partial: "Partly checked · coverage incomplete"
        case .failed: "Could not check"
        }
    }
    public static func read(root: URL, timing: BotRunnerScheduler.BotSchedule) throws -> [BotsShelfRecord] {
        let shelf = ShelfStore(dataRoot: root)
        let stored = try shelf.entriesByBot()
        let runs = try BotRunQueue(dataRoot: root).shelfRuns()
        let events = try BotEventStore(dataRoot: root).lastEvents(for: Set(timing.definitions.map(\.id)))
        return timing.definitions.map { bot in
            let entries = stored[bot.id] ?? []
            let event = events[bot.id]
            return BotsShelfRecord(definition: bot, entries: entries,
                                   nextRun: timing.dates[bot.id],
                                   missed: bot.cadence == .manual ? nil : timing.missed[bot.id], lastEvent: event?.record,
                                   wakeReadIssue: event?.issue,
                                   unattendedAllowed: timing.unattended,
                                   running: runs.active.contains(bot.id), queued: runs.queued.contains(bot.id),
                                   startedAt: runs.started[bot.id], runReadIssue: runs.issues[bot.id])
        }.sorted { $0.definition.createdAt < $1.definition.createdAt }
    }
}
