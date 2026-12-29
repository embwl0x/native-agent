import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ForPerson+Known.swift` | Whether the user knows a matter, when and by what evidence: only what showed it, opened it, read it aloud or was answered retires it, and knowing it retires alerts while a requested reminder keeps its chat copy. What predates the last two days the user spoke or stands behind a reply seen in that conversation is quiet without being known. An alert pinned to this Mac is told on the Mac and nowhere else |

extension ForPerson {
    public typealias Known = Experience.Known

    public static func known(_ matter: Experience) -> Known? {
        if let known = matter.known { return known }
        if let outcome = matter.outcome, outcome.domain == person { return .init(at: outcome.at ?? matter.updatedAt ?? matter.at, by: .answered) }
        guard matter.owes["decide"]?.phase == .accepted else { return nil }
        return .init(at: matter.updatedAt ?? matter.at, by: .answered)
    }

    public static func isUnknown(_ matter: Experience) -> Bool { reading(matter) == .unread }

    public func unknown() async throws -> [Experience] {
        try await matters().filter(Self.isUnknown)
    }

    public func news() async throws -> [Experience] {
        try news(in: await matters())
    }

    package func standingNews() async throws -> [Experience] {
        try news(in: await matters(), includingQuietFilings: true)
    }

    package func inboxNotes() async throws -> (rows: [Experience], news: Set<String>, issue: String?) {
        let rows = try await matters().filter(Self.isRow)
        do { return (rows, Set(try news(in: rows).map(\.id)), nil) }
        catch { return (rows, [], "I can't tell which notes are new. " + error.localizedDescription) }
    }

    public static let answer = "requested_result"

    private func news(in rows: [Experience], includingQuietFilings: Bool = false) throws -> [Experience] {
        var talks: SessionConversation?
        return try rows.filter { matter in
            guard Self.isUnknown(matter), !isBehind(matter), includingQuietFilings || !Self.filedQuietly(matter) else { return false }
            guard matter.owes["decide"] == nil, matter.face?.row?.tone != .failed, let place = Self.conversation(matter) else { return true }
            if talks == nil { talks = try SessionConversation(dataRoot: root) }
            guard let kind = talks?.kind(place) else { return false }
            return kind.isPersonConversation || matter.face?.from != Self.answer
        }
    }

    public func know(_ id: String, by evidence: Known.Evidence, at moment: Date = Date()) async throws {
        try await know(id, by: evidence, at: moment, reach: nil)
    }

    package func sawPiece(_ piece: Matter, at moment: Date) async throws {
        try await file(piece, doors: [], notice: .inbox)
        try await sawChange(piece.id, at: moment)
    }

    package func sawChange(_ id: String, at moment: Date) async throws {
        try await know(id, by: .seen, at: moment, reach: nil, onToday: true)
    }

    private func know(_ id: String, by evidence: Known.Evidence, at moment: Date, reach: Known.Reach?, onToday: Bool = false) async throws {
        try await write(id) { store in
            guard let current = try await store.experience(id) else { return }
            var known = Known(at: NativeTimestampFormat.fractionalZulu(moment), by: evidence)
            known.reach = reach
            if onToday { known.onToday = true }
            if let first = Self.known(current) {
                if let reach, reach.advances(first.reach) {
                    try await store.append([.known(known)], to: id)
                }
                return
            }
            try await store.append([.known(known)] + Self.deliveryClosures(current, because: evidence == .answered ? .answered : .read,
                keepingConversation: current.isReminder), to: id)
        }
    }

    public func know(telling message: String, by evidence: Known.Evidence, at moment: Date) async throws {
        for matter in try await unknown() where Self.tells(matter, message) { try await know(matter.id, by: evidence, at: moment) }
    }
}

extension ForPerson {
    public func isBehind(_ matter: Experience) -> Bool {
        guard !matter.isReminder, matter.owes["decide"] == nil, matter.face?.row?.tone != .failed else { return false }
        if let earlier = days.earlier, let at = NativeTimestampFormat.parseISO8601FractionalFirst(matter.at), at < earlier { return true }
        guard let place = Self.conversation(matter), let reached = caughtUp[place] else { return false }
        return matter.at <= reached
    }

    public func saw(_ matter: Experience, at moment: Date, reach: Known.Reach? = nil) async throws {
        try await know(matter.id, by: .seen, at: moment, reach: reach)
        guard let place = Self.conversation(matter), caughtUp[place].map({ $0 < matter.at }) != false else { return }
        try await ExperienceStore.at(root).catchUp(place, through: matter.at)
        caughtUp[place] = max(caughtUp[place] ?? matter.at, matter.at)
        publish()
    }

    public func saw(telling message: String, in session: String?, ended: Bool?, at moment: Date) async throws -> Bool {
        var matched = false
        for matter in try await matters() {
            let exact = matter.evidence.contains { ref in
                guard ref.source.hasPrefix(Matter.conversations), session.map({ ref.source == Matter.messages($0) }) != false else { return false }
                return ref.id == message || (UUID(uuidString: ref.id) == nil && TranscriptMessageID.derived(ref.id).uuidString == message)
            }
            guard exact || (Self.tells(matter, message) && session.map({ Self.conversation(matter) == $0 }) != false) else { continue }
            matched = true
            let complete = exact && ended == true && session != nil
            let entered = ended == nil && matter.known?.reach == .line
            if Self.isUnknown(matter) || entered || (complete && matter.known?.reach != .end) {
                try await saw(matter, at: moment, reach: complete ? .end : ended == nil ? .entered : exact ? .line : nil)
            }
        }
        return matched
    }
}

extension ForPerson {
    public static func conversation(_ matter: Experience) -> String? {
        guard matter.owes[Door.mac.key] == nil || matter.owes[Door.phone.key] != nil else { return nil }
        return switch matter.face?.row?.open.flatMap(FaceLink.init) {
        case .chat(let session)?, .message(_, let session)?: session
        default: nil
        }
    }

    public static func tells(_ matter: Experience, _ message: String) -> Bool {
        guard matter.face?.from != finishedPiece else { return false }
        return matter.id.hasSuffix(":" + message) || matter.evidence.contains { $0.id == message }
            || matter.owes[Door.conversation("").key]?.evidence?.id == message
    }

    struct Days: Sendable {
        private var latest: Date?
        private var before: Date?
        var earlier: Date? { before.map { Calendar.current.startOfDay(for: $0) } }

        mutating func include(_ row: Experience) {
            guard row.attribution.map({ $0.speaker == .owner }) ?? ForPerson.isFromThem(row),
                  let at = NativeTimestampFormat.parseISO8601FractionalFirst(row.at) else { return }
            guard let latest else { self.latest = at; return }
            if Calendar.current.isDate(at, inSameDayAs: latest) {
                self.latest = max(latest, at)
            } else if at > latest {
                before = latest
                self.latest = at
            } else if before.map({ at > $0 }) != false {
                before = at
            }
        }
    }

    func hearAnswers(_ rows: AsyncStream<Experience>) async {
        for await row in rows where row.kind == .heard {
            let before = days.earlier
            days.include(row)
            if days.earlier != before { publish() }
            do { try await answered(by: row) }
            catch { ExperienceStore.log("what the user's message answers was not kept: %@", error.localizedDescription) }
        }
    }

    private func answered(by row: Experience) async throws {
        let words = "conversation:"
        guard let place = row.owes["answer"]?.to, place.hasPrefix(words), Self.isFromThem(row),
              row.evidence.contains(where: { $0.source == "door" && Self.threads.contains($0.id) }),
              let moment = NativeTimestampFormat.parseISO8601FractionalFirst(row.at) else { return }
        for matter in try await unknown() where Self.conversation(matter) == String(place.dropFirst(words.count)) && Self.wasTold(matter, before: row.at) {
            try await know(matter.id, by: .answered, at: moment)
        }
    }

    private static let threads: Set<String> = ["telegram", "slack"]

    private static func isFromThem(_ row: Experience) -> Bool {
        guard let attribution = row.attribution else {
            return row.owes["answer"]?.to.hasPrefix("conversation:") == true && !row.evidence.contains { $0.source == "speaker" }
        }
        return switch attribution.speaker {
        case .owner, .person: true
        case .peer, .myself, .helper, .body, .unknown: false
        }
    }

    private static func wasTold(_ matter: Experience, before moment: String) -> Bool {
        (matter.updatedAt ?? matter.at) < moment && matter.owes.values.contains { owed in
            owed.phase == .accepted && Door(address: owed.to).map { threads.contains($0.surface) } == true
        }
    }
}

extension Experience {
    package var isReminder: Bool {
        notice == .requested && face?.from == "intention" && owes[Door.conversation("").key] != nil
    }
}
