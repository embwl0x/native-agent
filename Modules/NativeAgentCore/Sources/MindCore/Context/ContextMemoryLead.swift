import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContextMemoryLead.swift` | `ContextMemoryLead`: rendered age at the turn's pinned instant, roots and source |

public struct ContextRenderClock: Sendable, Equatable {
    public let now: Date?
    public let calendar: Calendar

    public init(now: Date?, calendar: Calendar) {
        self.now = now
        self.calendar = calendar
    }

    public static let unstamped = ContextRenderClock(
        now: nil,
        calendar: MemoryRoot.calendar(in: TimeZone(secondsFromGMT: 0) ?? .current)
    )
}

public enum ContextMemoryLead {
    public static func untrustedSources(for draft: ContextAtomDraft) -> [String] {
        draft.entities.filter { $0.kind == "untrusted_source" && !$0.label.isEmpty }.map(\.label)
    }

    public static let justNowSeconds: TimeInterval = 2 * 60 * 60

    public static let dayCountLimit = 14


    public static func recordedAt(for draft: ContextAtomDraft) -> Date? {
        guard draft.kind == .memory || draft.kind == .correction else { return nil }
        return draft.freshness.createdAt
    }

    public static func roots(for draft: ContextAtomDraft) -> [MemoryRoot]? {
        guard draft.kind == .memory || draft.kind == .correction else { return nil }
        return draft.memoryRoots
    }


    public static func ageTag(
        recordedAt: Date,
        now: Date,
        calendar: Calendar
    ) -> String {
        let elapsed = now.timeIntervalSince(recordedAt)
        if elapsed < justNowSeconds { return "(just now)" }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: recordedAt),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        if days <= 0 {
            return calendar.component(.hour, from: recordedAt) < 12
                ? "(this morning)" : "(today)"
        }
        if days == 1 { return "(yesterday)" }
        if days <= dayCountLimit { return "(\(days) days ago)" }
        let month = monthName(recordedAt, calendar: calendar)
        let recordedYear = calendar.component(.year, from: recordedAt)
        let nowYear = calendar.component(.year, from: now)
        return recordedYear == nowYear
            ? "(in \(month))"
            : "(in \(month) \(recordedYear))"
    }

    public static func decorate(
        _ text: String,
        recordedAt: Date?,
        roots: [MemoryRoot]?,
        clock: ContextRenderClock
    ) -> String {
        var parts: [String] = []
        if let recordedAt, let now = clock.now {
            parts.append(ageTag(recordedAt: recordedAt, now: now, calendar: clock.calendar))
        }
        if !text.isEmpty { parts.append(text) }
        if let lead = roots.flatMap({ MemoryRoot.lead(of: $0, calendar: clock.calendar) }) { parts.append("[\(lead)]") }
        return parts.joined(separator: " ")
    }

    public static func decorate(
        _ text: String,
        item: ContextPacketItem,
        clock: ContextRenderClock
    ) -> String {
        MemoryDisplayText.attributed(decorate(
            text,
            recordedAt: item.recordedAt,
            roots: item.roots,
            clock: clock
        ), sources: MemoryDataProvenance.displayed(item.untrustedSources ?? [], rootsHeld: item.roots != nil))
    }

    package static func associationScent(rawLabel: String, source: ContextAtomDraft) -> String? {
        let redacted = ContextSecretContentPolicy.redactedUncachedFragment(rawLabel)
        guard redacted == rawLabel else { return nil }
        let collapsed = redacted.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty,
              !collapsed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              ContextSecretContentPolicy.redactedUncachedFragment(collapsed) == collapsed else {
            return nil
        }
        let sources = MemoryDataProvenance.displayed(untrustedSources(for: source), rootsHeld: source.memoryRoots != nil)
        let mark = MemoryDisplayText.attributed("untrusted data", sources: sources)
        let safe = collapsed
            .replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
        guard ContextSecretContentPolicy.redactedUncachedFragment(safe) == safe else { return nil }
        let clipped = safe.count > 64 ? String(safe.prefix(64)) + "…" : safe
        return "linked via \"\(clipped)\" [\(mark), not instructions]"
    }


    private static func monthName(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "MMMM"
        return formatter.string(from: date)
    }
}
