import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ShelfEntry+Coverage.swift` | One wording for what a helper's check could not cover, and since when, for whoever reads the result. |

public struct ShelfCoverageGap: Codable, Equatable, Sendable {
    public let since: Date
    public let checks: Int
    public let reason: String?
    public var earlierUnread: Bool? = nil
}

struct ShelfCoverage: DoorAnswer {
    let complete: Bool
    let words: String
    let incompleteSince: String?
    let checksRunning: Int?
    let reason: String?
}

extension ShelfEntry {
    var completedWithIncompleteCoverage: Bool { runtimeStatus == .completed && runHealth == .partial }

    private static func day(_ date: Date) -> String { String(NativeTimestampFormat.plainZulu(date).prefix(10)) }

    var coverageWords: String? {
        if completedWithIncompleteCoverage {
            guard let gap = coverageGap else { return "coverage incomplete" }
            let unread = gap.earlierUnread == true ? "; whether earlier ones were is unknown, their record could not be read" : ""
            guard gap.checks > 1 else { return "coverage incomplete" + unread }
            return "coverage incomplete, \(gap.checks) checks running since " + Self.day(gap.since) + unread
        }
        return coverageRestoredFrom.map { "coverage restored, incomplete since " + Self.day($0) }
    }

    var coverageReason: String? {
        guard completedWithIncompleteCoverage, (sources ?? []).isEmpty, let reason = coverageGap?.reason else { return nil }
        return String(TurnSecretRedactor.redactText(reason).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300))
    }

    var coverage: ShelfCoverage? {
        coverageWords.map {
            ShelfCoverage(complete: !completedWithIncompleteCoverage, words: $0,
                incompleteSince: (coverageGap?.since ?? coverageRestoredFrom).map(NativeTimestampFormat.plainZulu),
                checksRunning: coverageGap?.checks, reason: coverageReason)
        }
    }

    mutating func placeCoverage(after gap: ShelfCoverageGap?, unread: Bool, reason: String?) {
        if completedWithIncompleteCoverage {
            coverageGap = ShelfCoverageGap(since: gap?.since ?? runAt, checks: (gap?.checks ?? 0) + 1, reason: reason,
                                           earlierUnread: unread ? true : gap?.earlierUnread)
        } else if coverageComplete == true {
            coverageRestoredFrom = gap?.since
        }
    }
}
