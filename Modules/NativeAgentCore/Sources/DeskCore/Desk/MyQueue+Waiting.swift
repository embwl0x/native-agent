import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MyQueue+Waiting.swift` | Interpret queue conditions, card evidence and readiness |

extension MyQueue {

    /// A door is a surface the user messages from, spelled as that turn's surface. A closed set: an unknown word is refused where it is
    /// accepted, so a step never waits on a door no message arrives through.
    public enum Door: String, CaseIterable, Equatable, Sendable {
        case chat, ios, telegram, slack

        public static var listed: String { allCases.map(\.rawValue).joined(separator: ", ") }
    }

    public enum When: Equatable, Sendable {
        case nextTurn, ownTurn
        /// Inferred repeats require the same free-time quiet as an own turn.
        case quiet
        case userWrites(door: Door?)
        case userHere, userAway
        case news(String)
        case signal(String)
        case afterCard(String)
        case at(Date)
        case every

        public init?(_ raw: String?, card: String? = nil) {
            let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = text.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == ":" })
            let head = parts.first.map { $0.lowercased() } ?? ""
            let rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            switch head {
            case "", "next_turn": self = .nextTurn
            case "own_turn": self = .ownTurn
            case "quiet": self = .quiet
            case "when_user_messages":
                guard !rest.isEmpty else { self = .userWrites(door: nil); return }
                guard let door = Door(rawValue: rest.lowercased()) else { return nil }
                self = .userWrites(door: door)
            case "when_user_here": self = .userHere
            case "when_user_away": self = .userAway
            case "on_news":
                guard !rest.isEmpty else { return nil }
                self = .news(rest)
            case "on":
                guard !rest.isEmpty, !rest.hasPrefix("schedule:") else { return nil }
                if rest.hasPrefix("file.changed:") {
                    let path = String(rest.dropFirst("file.changed:".count))
                    guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                    self = .signal("file.changed:" + (path as NSString).expandingTildeInPath)
                } else { self = .signal(rest) }
            case "after_card":
                let id = rest.isEmpty ? (card ?? "") : rest
                guard !id.isEmpty else { return nil }
                self = .afterCard(id)
            case "at":
                guard let date = Self.time(rest) else { return nil }
                self = .at(date)
            case "every": self = .every
            default:
                guard let date = Self.time(text) else { return nil }
                self = .at(date)
            }
        }

        static func time(_ text: String) -> Date? {
            timeReading(text).date
        }

        /// Reject incomplete fragments and store absolute ISO moments so readiness uses the same time reading.
        public static func timeReading(_ raw: String) -> (date: Date?, interpretation: String) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            func read(_ date: Date) -> String {
                ISO8601DateFormatter().string(from: date) + " (Mac zone " + TimeZone.current.identifier + ")"
            }
            func local(_ date: Date, reading: String) -> (date: Date?, interpretation: String) {
                // Repeated autumn minutes need an explicit offset because either instant would be a guess.
                var calendar = Calendar.current
                calendar.timeZone = .current
                let clock = calendar.dateComponents([.hour, .minute, .second], from: date)
                let beforeDay = calendar.startOfDay(for: date).addingTimeInterval(-1)
                let first = calendar.nextDate(after: beforeDay, matching: clock, matchingPolicy: .strict, repeatedTimePolicy: .first)
                let last = calendar.nextDate(after: beforeDay, matching: clock, matchingPolicy: .strict, repeatedTimePolicy: .last)
                if let first, let last, first != last {
                    return (nil, reading + "; this local clock time occurs twice: " + read(first) + " or " + read(
                        last) + "; supply an ISO timestamp with its UTC offset")
                }
                return (date, reading)
            }
            if text.hasSuffix("Z"), let dot = text.firstIndex(of: ".") {
                let digits = text[text.index(after: dot)..<text.index(before: text.endIndex)]
                if !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                   let fraction = Double("0." + digits), let whole = DeskClock.parseISO(String(text[..<dot]) + "Z") {
                    let date = whole.addingTimeInterval(fraction)
                    return (date, read(date))
                }
            }
            if let date = DeskClock.parseISO(text) { return (date, read(date)) }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = .current
            format.isLenient = false
            for pattern in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
                format.dateFormat = pattern
                if let date = format.date(from: text), format.string(from: date) == text { return local(date, reading: read(date)) }
            }
            guard !text.isEmpty else { return (nil, "no date/time words were supplied") }
            guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else {
                return (nil, "the system date reader is unavailable; supply an ISO timestamp with its zone")
            }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let matches = detector.matches(in: text, range: range)
            let readings = matches.compactMap { match -> String? in
                guard let date = match.date, let span = Range(match.range, in: text) else { return nil }
                return "\"" + String(text[span]) + "\" as " + read(date)
            }.joined(separator: "; ")
            guard matches.count == 1, let match = matches.first, match.range == range, let date = match.date,
                  match.duration == 0 else {
                return (nil, readings.isEmpty ? "the system found no date/time" : "the system read " + readings + "; it did not identify one complete instant")
            }
            return match.timeZone == nil || match.timeZone?.identifier == TimeZone.current.identifier
                ? local(date, reading: "the system read " + readings) : (date, "the system read " + readings)
        }

        /// Keep after_card identity on DeskStep.card so readiness uses the same approval.
        public var stored: String {
            switch self {
            case .nextTurn: "next_turn"
            case .ownTurn: "own_turn"
            case .quiet: "quiet"
            case .userWrites(let door): "when_user_messages" + (door.map { " " + $0.rawValue } ?? "")
            case .userHere: "when_user_here"
            case .userAway: "when_user_away"
            case .news(let words): "on_news " + words
            case .signal(let name): "on " + name
            case .afterCard: "after_card"
            case .at(let date): Self.storedMoment(date)
            case .every: "every"
            }
        }

        fileprivate static func storedMoment(_ date: Date) -> String {
            let seconds = date.timeIntervalSinceReferenceDate
            let whole = seconds.rounded(.down)
            let nanos = Int(((seconds - whole) * 1_000_000_000).rounded())
            let stamp = NativeTimestampFormat.plainZulu(Date(timeIntervalSinceReferenceDate: whole + (nanos == 1_000_000_000 ? 1 : 0)))
            guard nanos > 0, nanos < 1_000_000_000 else { return "at " + stamp }
            return "at " + stamp.dropLast() + String(format: ".%09dZ", nanos)
        }

        public var card: String? { if case .afterCard(let id) = self { id } else { nil } }
    }

    /// An after_card step its card's settle released to run on its own: the card had no continued turn to hand it to. A card that continues a
    /// turn hands its steps to that turn instead (`AgentScreen.resume`), so a card answer never wakes a second turn.
    private static let legacyCardRelease = "card_released"
    private static let cardReleasePrefix = legacyCardRelease + ":"

    package static func cardReleaseStatus(_ card: String) -> String { cardReleasePrefix + card }

    static func isCardReleaseStatus(_ status: String?) -> Bool {
        status == legacyCardRelease || status?.hasPrefix(cardReleasePrefix) == true
    }

    package static func cardIsReleased(_ entry: Entry, card: String, completedCards: Set<String> = []) -> Bool {
        if entry.step.status == cardReleaseStatus(card) { return true }
        guard entry.step.status == legacyCardRelease else { return false }
        return legacyCardReleaseEvidence(entry, card: card) ?? completedCards.contains(card)
    }

    package static func cardNeedingReleaseEvidence(_ entry: Entry) -> String? {
        guard entry.step.status == legacyCardRelease, case .afterCard(let card)? = when(entry),
              legacyCardReleaseEvidence(entry, card: card) == nil else { return nil }
        return card
    }

    private static func legacyCardReleaseEvidence(_ entry: Entry, card: String) -> Bool? {
        // A retained transition must match this filing and card. When the history was trimmed, check the card's outcome.
        let previous = entry.item.refs.reversed().lazy.compactMap { ref -> DeskStep? in
            if case .step(let step) = ref.kind { return step }
            return nil
        }.drop(while: {
            $0.status == legacyCardRelease && $0.filedAt == entry.step.filedAt && When($0.when, card: $0.card) == .afterCard(card)
        }).first
        return previous.map {
            !isCardReleaseStatus($0.status) && $0.filedAt == entry.step.filedAt && When($0.when, card: $0.card) == .afterCard(card)
        }
    }

    public static let freeAfter: TimeInterval = 30 * 60

    public static func shown(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = Calendar.current.isDate(date, inSameDayAs: Date()) ? "'at' HH:mm" : "EEE MMM d 'at' HH:mm"
        return format.string(from: date)
    }

    public static func when(_ entry: Entry) -> When? {
        guard entry.step.causalWait == nil else { return nil }
        guard !entry.step.when.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return When(entry.step.when, card: entry.step.card)
    }


    /// Direct one-shot delivery closes itself; rhythms and other conditions remain the agent's decision.
    public enum Until: Equatable, Sendable {
        case once
        case time(Date)
        case standing
        case words(String)

        public init(_ raw: String?) {
            let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = text.lowercased()
            if text.isEmpty || lower == "once" { self = .once }
            else if lower == "standing" { self = .standing }
            else if lower.hasPrefix("at "), let date = When.time(String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)) { self = .time(date) }
            else if let date = When.time(text) { self = .time(date) }
            else { self = .words(text) }
        }

        public var stored: String? {
            switch self {
            case .once: nil
            case .time(let date): When.storedMoment(date)
            case .standing: "standing"
            case .words(let words): words
            }
        }

        public var endsAt: Date? { if case .time(let date) = self { date } else { nil } }
    }

    public static func until(_ entry: Entry) -> Until { Until(entry.step.until) }

    /// Words said as they are at the moment, only for the agent's own steps and promises to the user; a worded end condition needs the agent's
    /// judgment on every occurrence.
    public static func spoken(_ entry: Entry) -> String? {
        guard entry.step.origin == "self" || entry.owedToPerson, let words = entry.step.say,
              !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if case .words = until(entry) { return nil }
        return words
    }

    public static func isOver(_ entry: Entry, at now: Date) -> Bool {
        until(entry).endsAt.map { now >= $0 } ?? false
    }


    public struct Context: Sendable {
        public var now: Date
        /// Own wakes exclude person- or peer-started turns.
        /// Approval readiness requires the user's approval and confirmed success.
        public var ownTurn: Bool
        public var completedCards: Set<String>
        public var userWrote: @Sendable (_ door: Door?, _ since: Date) throws -> Bool
        public var occurrence: @Sendable (_ step: DeskStep, _ now: Date) -> Date?
        public var presence: @Sendable () -> (here: Bool, since: Date)?

        public init(now: Date, ownTurn: Bool, completedCards: Set<String>,
                    userWrote: @escaping @Sendable (_ door: Door?, _ since: Date) throws -> Bool,
                    occurrence: @escaping @Sendable (_ step: DeskStep, _ now: Date) -> Date? = { _, _ in nil },
                    presence: @escaping @Sendable () -> (here: Bool, since: Date)? = { nil }) {
            self.now = now; self.ownTurn = ownTurn; self.completedCards = completedCards; self.userWrote = userWrote
            self.occurrence = occurrence
            self.presence = presence
        }
    }

    public enum Readiness: Sendable {
        case ready, waiting, unavailable(String)
    }

    public static func readiness(_ entry: Entry, _ context: Context) -> Readiness {
        if entry.step.causalWait != nil { return .waiting }
        guard when(entry) != nil else {
            return .unavailable("The saved condition '\(entry.step.when)' is unavailable. Repair this step's condition before continuing it.")
        }
        do { return try checkedReady(entry, context) ? .ready : .waiting }
        catch { return .unavailable("Readiness is unavailable: \(error.localizedDescription). Repair the named evidence before continuing this step.") }
    }

    private static func checkedReady(_ entry: Entry, _ context: Context) throws -> Bool {
        guard entry.step.status != "stopped", !isOver(entry, at: context.now), let condition = when(entry) else { return false }
        switch condition {
        case .nextTurn: return true
        case .ownTurn, .quiet: return context.ownTurn
        case .afterCard(let card): return cardIsReleased(entry, card: card, completedCards: context.completedCards)
        case .at(let date): return context.now >= date
        case .every: return context.occurrence(entry.step, context.now) != nil
        case .userHere, .userAway:
            guard let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt),
                  let presence = context.presence(), presence.since > filed else { return false }
            return presence.here == (condition == .userHere)
        case .news, .signal:
            return !releaseNotes(for: entry).isEmpty
        case .userWrites(let door):
            guard let since = DeskClock.parseISO(entry.step.filedAt ?? entry.item.updatedAt) else { return false }
            return try context.userWrote(door, since)
        }
    }

    /// Bind release evidence to the current condition and consume it on handling; prose cannot carry identity.
    public static func releaseNotes(for entry: Entry) -> [DeskNote] {
        guard let condition = when(entry),
              let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt) else { return [] }
        let handled = entry.item.notes.filter { $0.author == "agent" && !$0.text.hasPrefix("Said ") }
            .compactMap { note in
                if let occurrence = note.carriedOccurrence { return MyQueueCarried.occurrenceDate(occurrence) }
                return DeskClock.parseISO(note.ts)
            }.max()
        let floor = max(filed, handled ?? filed)
        return entry.item.notes.filter {
            $0.author == "system" && $0.releaseCondition == condition.stored
                && DeskClock.parseISO($0.ts).map { $0 > floor } == true
        }
    }
}
