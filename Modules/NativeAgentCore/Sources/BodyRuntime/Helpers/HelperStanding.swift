import Foundation
import NativeAgentShared
// Blueprint: | `HelperStanding.swift` | A helper's one summary for the brief it has now: its last reply, its last check, the last check that covered everything and what is still missing |

public struct HelperStanding: Equatable, Sendable {
    public private(set) var newest: ShelfEntry?
    public private(set) var latest: ShelfEntry?
    public private(set) var lastCompleted: ShelfEntry?
    public private(set) var lastReply: ShelfEntry?
    public private(set) var lastCheck: ShelfEntry?
    public private(set) var lastCovered: ShelfEntry?
    public private(set) var earlierRuns = 0
    private(set) var checks = 0
    private(set) var completedChecks = 0
    private(set) var partialChecks = 0

    public init(_ entries: [ShelfEntry], assignment: Int) {
        for entry in entries {
            if newest.map({ $0.runAt < entry.runAt }) ?? true { newest = entry }
            guard entry.briefVersion == assignment else { earlierRuns += 1; continue }
            func take(_ held: inout ShelfEntry?) {
                if held.map({ $0.runAt <= entry.runAt }) ?? true { held = entry }
            }
            take(&latest)
            let completed = entry.runtimeStatus == .completed
            if completed { take(&lastCompleted) }
            if entry.asked == true {
                if completed { take(&lastReply) }
                continue
            }
            take(&lastCheck)
            checks += 1
            guard completed else { continue }
            completedChecks += 1
            if entry.completedWithIncompleteCoverage { partialChecks += 1 }
            if entry.coverageComplete == true { take(&lastCovered) }
        }
    }

    public var told: ShelfEntry? {
        guard let latest, latest.asked == true, latest.runtimeStatus == .completed, let check = lastCheck, check.fellShort else { return latest }
        return check
    }

    public var missing: [String] {
        guard let check = lastCheck, check.completedWithIncompleteCoverage else { return [] }
        return check.uncertainties
    }

    public var line: String? {
        guard newest != nil else { return nil }
        guard latest != nil else { return "Not run since its brief changed." }
        var words: [String] = []
        if let check = lastCheck { words.append(Self.words(check)) }
        if lastCheck?.completedWithIncompleteCoverage == true {
            words.append(lastCovered.map { "last covered everything " + Self.date($0) } ?? "no full check on record")
        }
        if let lastReply { words.append((words.isEmpty ? "Last reply " : "last reply ") + Self.date(lastReply)) }
        return words.isEmpty ? nil : words.joined(separator: " · ") + "."
    }

    private static func date(_ entry: ShelfEntry) -> String { BotsShelfRecord.shortDate(entry.runAt) }

    private static func words(_ check: ShelfEntry) -> String {
        let at = date(check)
        return switch check.runtimeStatus {
        case .completed: "Last checked " + at + (check.completedWithIncompleteCoverage ? ", " + (check.coverageWords ?? "coverage incomplete") : "")
        case .failed: "Its check " + at + " failed"
        case .stopped: "Its check " + at + " was stopped"
        case .interrupted: "Its check " + at + " was interrupted"
        case .waitingForApproval: "Its check " + at + " stopped for approval"
        case .waitingOnPerson: "Its check " + at + " stopped to ask a question"
        }
    }
}

extension ShelfEntry {
    var fellShort: Bool { completedWithIncompleteCoverage || [.failed, .stopped, .interrupted].contains(runtimeStatus) }

    public var told: String {
        let reply = actualReply.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([reply.isEmpty ? "No reply saved." : actualReply] + runDetails).joined(separator: "\n\n")
    }

    var runDetails: [String] {
        var words: [String] = []
        if let statusDetail { words.append(statusDetail) }
        if let coverageWords { words.append(coverageWords.prefix(1).uppercased() + String(coverageWords.dropFirst()) + ".") }
        words += uncertainties.filter { $0 != statusDetail }
        return words
    }
}
