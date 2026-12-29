import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MyQueue+Waiting.swift` | Interpret queue conditions, read card and release evidence, and note the release a moment carried |

extension MyQueue {

    public enum Door: String, CaseIterable, Equatable, Sendable {
        case chat, ios, telegram, slack

        public static var listed: String { allCases.map(\.rawValue).joined(separator: ", ") }
    }

    public enum When: Equatable, Sendable {
        case ownTurn
        case userWrites(about: String?)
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
            case "", "next_turn", "own_turn", "quiet": self = .ownTurn
            case "when_user_messages":
                if rest.isEmpty { self = .userWrites(about: nil) }
                else if let door = Door(rawValue: rest.lowercased()) { self = .userWrites(about: door.rawValue) }
                else {
                    guard DeskWaitRow.userBinding(rest) != nil else { return nil }
                    self = .userWrites(about: rest)
                }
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

        public init?(said text: String) {
            if let news = text.wholeMatch(of: /(?i)\s*(?:on[ _])?news\s*(?:about\s|of\s|:)\s*(.+)/.dotMatchesNewlines()) {
                let words = news.1.trimmingCharacters(in: .whitespacesAndNewlines)
                self = .news(words.wholeMatch(of: /“([^“”]+)”/.dotMatchesNewlines()).map { String($0.1) } ?? words)
            } else { self.init(text) }
        }

        static func time(_ text: String) -> Date? {
            timeReading(text).date
        }

        public static func timeReading(_ raw: String) -> (date: Date?, interpretation: String) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            func read(_ date: Date) -> String {
                NativeTimestampFormat.plainZulu(date) + " (Mac zone " + TimeZone.current.identifier + ")"
            }
            func local(_ date: Date, reading: String) -> (date: Date?, interpretation: String) {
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

        public var stored: String {
            switch self {
            case .ownTurn: "own_turn"
            case .userWrites(let about): "when_user_messages" + (about.map { " " + $0 } ?? "")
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
            return unsafe "at " + stamp.dropLast() + String(format: ".%09dZ", nanos)
        }

        public var card: String? { if case .afterCard(let id) = self { id } else { nil } }
    }

    package static func cardIsReleased(_ entry: Entry, card: String, completedCards: Set<String> = []) -> Bool {
        if entry.step.status == .cardReleased(card) { return true }
        guard entry.step.status == .legacyCardReleased else { return false }
        return legacyCardReleaseEvidence(entry, card: card) ?? completedCards.contains(card)
    }

    package static func cardNeedingReleaseEvidence(_ entry: Entry) -> String? {
        guard entry.step.status == .legacyCardReleased, case .afterCard(let card)? = when(entry),
              legacyCardReleaseEvidence(entry, card: card) == nil else { return nil }
        return card
    }

    private static func legacyCardReleaseEvidence(_ entry: Entry, card: String) -> Bool? {
        let previous = entry.item.refs.reversed().lazy.compactMap { ref -> DeskStep? in
            if case .step(let step) = ref.kind { return step }
            return nil
        }.drop(while: {
            $0.status == .legacyCardReleased && $0.filedAt == entry.step.filedAt && When($0.when, card: $0.card) == .afterCard(card)
        }).first
        return previous.map {
            !$0.statusIsUnreadable && $0.status?.isCardRelease != true && $0.filedAt == entry.step.filedAt
                && When($0.when, card: $0.card) == .afterCard(card)
        }
    }

    package static func news(_ words: String) -> String { "news about “" + words + "”" }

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

    package static func signals(_ step: DeskStep, at now: Date, clearingWait: Bool = false) -> Set<String> {
        guard step.canRun,
              step.ends.endsAt.map({ now < $0 }) ?? true else { return [] }
        if !clearingWait, let wait = step.causalWait { return Set(wait.trigger.signals) }
        var names = step.readSignals
        if case .signal(let name)? = When(step.when, card: step.card) { names.insert(name) }
        return names
    }

    package static func releasedSignals(_ entry: Entry, through at: Date) -> Set<String> {
        Set(releaseNotes(for: entry).compactMap { note in
            guard let date = DeskClock.parseISO(note.ts), date <= at,
                  case .signal(let signal)? = When(note.releaseCondition) else { return nil }
            return signal
        })
    }

    public enum Until: Equatable, Sendable {
        case once
        case time(Date)
        case standing

        public init?(_ raw: String?) {
            let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = text.lowercased()
            if text.isEmpty || lower == "once" { self = .once }
            else if lower == "standing" { self = .standing }
            else if lower.hasPrefix("at "), let date = When.time(String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)) { self = .time(date) }
            else if let date = When.time(text) { self = .time(date) }
            else { return nil }
        }

        public var stored: String? {
            switch self {
            case .once: nil
            case .time(let date): When.storedMoment(date)
            case .standing: "standing"
            }
        }

        public var endsAt: Date? { if case .time(let date) = self { date } else { nil } }
    }

    public static func until(_ entry: Entry) -> Until { entry.step.ends }

    public static func spoken(_ entry: Entry) -> String? {
        guard entry.step.origin == "self" || entry.owedToPerson, let words = entry.step.say,
              !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, entry.step.aim == nil else { return nil }
        return words
    }

    package static func spokeUnderOccurrence(_ entry: Entry, words: String) -> Bool {
        guard let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt) else { return false }
        return entry.item.notes.contains { note in
            note.author == "agent" && (note.text.hasPrefix("Said ") || note.text.hasPrefix("Filed ")) && note.text.hasSuffix(": \"" + words + "\"")
                && note.carriedOccurrence.flatMap(MyQueueCarried.occurrenceDate).map { $0 >= filed } == true
        }
    }

    public static func isOver(_ entry: Entry, at now: Date) -> Bool {
        until(entry).endsAt.map { now >= $0 } ?? false
    }


    public struct Context: Sendable {
        public var now: Date
        public var completedCards: Set<String>
        public var occurrence: @Sendable (_ step: DeskStep, _ now: Date) -> Date?
        public var presence: @Sendable () -> (here: Bool, since: Date)?
        package var pursuitReturns: [String: PursuitReturn] = [:]
        package var latestOccurrences: [String: String] = [:]
        package var lastEnded: [String: Date] = [:]

        package func lastMoment(_ subject: String) -> Date? {
            latestOccurrences[subject].flatMap(MyQueueCarried.occurrenceDate)
        }

        public init(now: Date, completedCards: Set<String>,
                    occurrence: @escaping @Sendable (_ step: DeskStep, _ now: Date) -> Date? = { _, _ in nil },
                    presence: @escaping @Sendable () -> (here: Bool, since: Date)? = { nil }) {
            self.now = now; self.completedCards = completedCards
            self.occurrence = occurrence
            self.presence = presence
        }
    }

    package static func listeningSince(_ entry: Entry) -> Date? {
        guard let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt) else { return nil }
        let handled = entry.item.notes.compactMap { $0.carriedOccurrence.flatMap(MyQueueCarried.occurrenceDate) }.max()
        return max(filed, handled ?? filed)
    }

    public static func releaseNotes(for entry: Entry) -> [DeskNote] {
        guard let condition = when(entry), let floor = listeningSince(entry) else { return [] }
        return entry.item.notes.filter {
            guard $0.author == "system", let cause = $0.releaseCondition,
                  let at = DeskClock.parseISO($0.ts), at > floor else { return false }
            if entry.step.question != nil, case .signal? = When(cause) { return true }
            return cause == condition.stored
        }
    }

    package static func consumeRelease(_ item: DeskItem, once: String, store: DeskStore) async throws {
        guard let entry = Self.entry(item), let condition = when(entry), let released = MyQueueCarried.occurrenceDate(once) else { return }
        switch condition {
        case .news, .signal: break
        case .every where entry.step.question != nil && !releaseNotes(for: entry).isEmpty: break
        default: return
        }
        let text = entry.step.watch != nil && released == entry.step.filedAt.flatMap(DeskClock.parseISO)
            ? "I checked the watch " + shown(released) + "."
            : "Came back to me with what was released " + shown(released) + "."
        try await store.appendNoteIfAbsent(item.handle, marker: text, text: text, author: "agent", carriedOccurrence: once)
    }
}
