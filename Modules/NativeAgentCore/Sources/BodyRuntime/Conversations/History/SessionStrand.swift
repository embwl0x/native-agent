import Dispatch
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `SessionStrand.swift` | `SessionStrand`: the agent's life as one room sees it, a list of settled moments. The user's own exchanges stand whole in every room where the agent is itself, every other moment is one line, and one someone the user has not trusted steered is a line without words; an opening keeps which moments it saw, so only what settles after it is news; `elsewhereAudience` alone decides who may see it |

package struct SessionStrand: Sendable {
    package static let reach = 1_000_000
    static let besideReach = 30_000

    package struct Member: Sendable {
        package let id: String
        let at: Date
        let name: String?
        let kind: ChatThreadKind
        package let usersDoor: Bool
        package let holdsMessages: Bool
        let address: String
    }

    package struct Lineage: Sendable {
        package let key: String?
        package let conversations: [String]
        let runs: Set<String>
        var saw: [String: Seen]
        var localOnly = false
        var here: String?
    }

    struct Seen: Sendable {
        let stamp: SnapshotTailOpLog.FileStamp?
        var from: Int? = nil
        var runs: Set<String>? = nil
        var opening: Set<String> = []

        func presented(_ row: HistoryChatMessage) -> Bool {
            row.role == "user" && row.savedMessageID.map(opening.contains) == true
        }

        func lacks(_ moment: SettledMoment) -> Bool {
            if let runs { return runs.isDisjoint(with: moment.runs) }
            return lacks(place: moment.place)
        }

        func lacks(place: Int?) -> Bool {
            if let from { return place.map { $0 >= from } ?? false }
            return switch stamp {
            case .absent?: true
            case .present(_, _, let size, _, _, _, _)?: place.map { $0 >= Int(size) } ?? false
            case nil: false
            }
        }
    }

    struct Unreadable: Error {
        let conversation: String
        let cause: any Error
    }

    struct Unrecorded: LocalizedError {
        let errorDescription: String?
    }

    let own: String
    package let atUsersDoor: Bool
    let here: String?
    package let members: [Member]
    private let key: String
    let owner: String?
    private let dataRoot: URL

    package static func view(from sessionID: String, dataRoot: URL, turn: Turn) throws -> SessionStrand? {
        guard turn.workingHelper == nil, try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot),
              try TurnEngine.elsewhereAudience(root: dataRoot, sessionID: sessionID, turn: turn) == .personContinuity else { return nil }
        return try beside(sessionID, dataRoot: dataRoot)
    }

    static func atUsersDoor(_ sessionID: String, dataRoot: URL) throws -> SessionStrand? {
        guard try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) else { return nil }
        return try beside(sessionID, dataRoot: dataRoot).flatMap { $0.atUsersDoor ? $0 : nil }
    }

    static func telegramAuthor(in row: [String: JSONValue], owner: String?) -> String? {
        guard let owner, row["source"]?.stringValue.map(ChatThreadKind.normalizedSource) == "telegram",
              row["sourceKey"] == .string("telegram:" + owner) else { return nil }
        return owner
    }

    static func address(_ id: String, kind: ChatThreadKind?, user: Bool) -> String {
        let audience: String
        if id == Attention.stream { audience = "My thoughts" }
        else if user { audience = "User chat" }
        else if kind?.isPeerConversation == true { audience = "Agent chat" }
        else if kind?.isOwnWork == true { audience = "My work" }
        else if kind?.isPersonConversation == true { audience = "Direct chat" }
        else if kind == .channel { audience = "Channel" }
        else { audience = "Conversation" }
        let tag = UUID(uuidString: id) == nil ? SHA256Hex.of(utf8: id, prefixBytes: 2) : String(id.prefix(4))
        return "[" + audience + " " + tag + "] "
    }

    private static func beside(_ sessionID: String, dataRoot: URL) throws -> SessionStrand? {
        let index = try ChatSessionIndexFile.snapshot(at: DataRootPaths.chatSessionIndex(in: dataRoot))
        let sessions = index.sessionConversation
        guard !sessions.isHelper(sessionID) else { return nil }
        let owner = TurnRunner.telegramOwnerId(dataRoot: dataRoot)
        func usersDoor(_ row: [String: JSONValue], _ id: String) -> Bool {
            guard id != Attention.stream, sessions.kind(id)?.isPersonConversation == true else { return false }
            switch row["source"]?.stringValue.map(ChatThreadKind.normalizedSource) {
            case "app"?, "ios"?: return true
            default: return telegramAuthor(in: row, owner: owner) != nil
            }
        }
        let members = index.rows.compactMap { row -> Member? in
            guard let id = row["id"]?.stringValue, id != sessionID || id == Attention.stream, !sessions.isHelper(id),
                  NativeAgentChatSessionID.normalizedPathComponent(id) == id, row["archived"] != .bool(true) else { return nil }
            let last = row["lastMessageAt"]?.stringValue
            let at = last.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst) ?? .distantFuture
            let kind = sessions.kind(id) ?? .unclassified, user = usersDoor(row, id)
            return Member(id: id, at: at, name: row["title"]?.stringValue, kind: kind, usersDoor: user,
                          holdsMessages: (row["messageCount"]?.integerValue ?? 0) > 0 || last != nil,
                          address: address(id, kind: kind, user: user))
        }.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
        let root = SHA256Hex.of(utf8: dataRoot.standardizedFileURL.path, prefixBytes: 6)
        let user = index.byID[sessionID].map { usersDoor($0, sessionID) } == true
        return SessionStrand(own: sessionID, atUsersDoor: user, here: user ? address(sessionID, kind: .direct, user: true) : nil, members: members,
                             key: "user-strand-" + root, owner: owner, dataRoot: dataRoot)
    }

    static func run(_ row: HistoryChatMessage) -> String? {
        let shape = row.replayShape
        return shape.hasRun ? shape.runID : nil
    }

    static func transcript(_ id: String, reader: SessionHistoryReader) async throws -> StandingTranscripts.Reading {
        do {
            return try await reader.standing(id)
        } catch {
            if error is CancellationError { throw error }
            throw Unreadable(conversation: id, cause: error)
        }
    }

    struct Woven: Sendable {
        let hasOpening: Bool
        let room: [HistoryChatMessage]
        let rows: [HistoryChatMessage]
        let lineage: Lineage
        let unread: [Unreadable]
        let tallies: [StandingTranscripts.Tally]
        let trace: ContextStageTrace
    }

    private func stamp(of member: Member) -> SnapshotTailOpLog.FileStamp? {
        SnapshotTailOpLog.fileStamp(DataRootPaths.liveTranscript(member.id, in: dataRoot))
    }

    func freshOpening() -> Lineage {
        var saw = members.reduce(into: [String: Seen]()) { result, member in
            if member.kind.isPersonConversation { result[member.id] = Seen(stamp: stamp(of: member)) }
        }
        saw[own] = Seen(stamp: SnapshotTailOpLog.fileStamp(DataRootPaths.liveTranscript(own, in: dataRoot)))
        return Lineage(key: nil, conversations: [], runs: [], saw: saw)
    }

    func woven(own saved: [HistoryChatMessage], opening causes: [ExperienceStore.CausingTurn] = [],
               work: ChatSession.WorkOpening? = nil, current: String?, before cut: Date? = nil,
               reader: SessionHistoryReader) async throws -> Woven {
        var trace = ContextStageTrace(turn: nil), company = Company(dataRoot), read: UInt64 = 0, telling: UInt64 = 0
        func clock() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        let opened = clock()
        var saw = members.reduce(into: [String: Seen]()) { $0[$1.id] = Seen(stamp: stamp(of: $1)) }
        let room = try SettledMoment.room(saved).addressed(here, in: own)
        var contributors = room.rows.isEmpty ? [] : [own], tallies: [StandingTranscripts.Tally] = []
        var unread: [Unreadable] = []
        let held = room.runs.union([current].compactMap { $0 })
        var consulted: [String: StandingTranscripts.Reading] = [:]
        let matter = try await self.matter(causes, work: work, before: cut, besides: held, reader: reader, among: &company, consulted: &consulted)
        var weave = Weave(own: room, in: own, holding: matter.reduce(into: held) { $0.formUnion($1.runs) }, reaching: atUsersDoor)
        trace.record(.weaveOwn, nanoseconds: clock() - opened - company.asking, of: .promptRead)
        for member in members {
            guard try weave.reaches(member) else { break }
            try Task.checkCancellation()
            do {
                let reading = clock()
                let found: StandingTranscripts.Reading?
                if let source = consulted.removeValue(forKey: member.id) { found = source }
                else { found = try await transcript(of: member, reader: reader) }
                read += clock() - reading
                guard let other = found, let standing = other.value else { continue }
                if let missing = standing.replay.missing { unread.append(Unreadable(conversation: member.id, cause: missing)) }
                let asked = company.asking, known = weave.runs, start = clock()
                let told = try self.told(standing, of: member, among: &company)
                saw[member.id] = Seen(stamp: standing.stamp, runs: told.runs)
                let taken = told.units.filter { known.isDisjoint(with: $0.runs) && Self.stands($0.settled, before: cut) }
                tallies.append(other.tally)
                if atUsersDoor, member.usersDoor, !taken.isEmpty { contributors.append(member.id) }
                weave.take(taken)
                telling += clock() - start - (company.asking - asked)
            } catch let failure as Unreadable where !(atUsersDoor && member.usersDoor) { unread.append(failure) }
        }
        for (id, source) in consulted {
            tallies.append(source.tally)
            if let missing = source.value?.replay.missing { unread.append(Unreadable(conversation: id, cause: missing)) }
        }
        for unit in matter where unit.runs.isEmpty {
            saw[unit.conversation]?.opening.formUnion(unit.rows.compactMap(\.savedMessageID))
        }
        let ordering = clock()
        if !atUsersDoor { try weave.keep(from: BesideWindow.start(of: own, dataRoot: dataRoot, units: weave.beside)) }
        let woven = matter.flatMap(\.rows) + weave.rows
        trace.record(.weaveRead, nanoseconds: read, of: .promptRead)
        trace.record(.weaveTrust, nanoseconds: company.asking, of: .promptRead)
        trace.record(.weaveMoments, nanoseconds: telling, of: .promptRead)
        trace.record(.weaveOrder, since: ordering, of: .promptRead)
        return Woven(hasOpening: !matter.isEmpty, room: room.rows, rows: woven,
                     lineage: Lineage(key: atUsersDoor ? key : nil, conversations: contributors, runs: weave.runs, saw: saw, here: here),
                     unread: unread, tallies: tallies, trace: trace)
    }

    private static func stands(_ at: Date, before cut: Date?) -> Bool { cut.map { at <= $0 } ?? true }

    private func matter(_ causes: [ExperienceStore.CausingTurn], work: ChatSession.WorkOpening?, before cut: Date?, besides held: Set<String>,
                        reader: SessionHistoryReader, among company: inout Company, consulted: inout [String: StandingTranscripts.Reading]) async throws -> [Unit] {
        var units: [Unit] = [], wantedByRoom: [String: Set<String>] = [:]
        for turn in causes { wantedByRoom[turn.conversation, default: []].formUnion(turn.runs) }
        if let work { wantedByRoom[work.session, default: []].insert(work.run) }
        for (conversation, wanted) in wantedByRoom.sorted(by: { $0.key < $1.key }) {
            guard let member = members.first(where: { $0.id == conversation }) else { continue }
            do {
                guard let other = try await transcript(of: member, reader: reader), let standing = other.value else { continue }
                consulted[conversation] = other
                let link = work?.session == conversation ? work : nil
                let moments = try standing.moments
                var caused = moments.filter { !wanted.isDisjoint(with: $0.runs) }
                if let link, caused.isEmpty {
                    let rows = standing.replay.messages, exchanges = ExchangeRuns(rows)
                    let run = exchanges.of(link.run, in: conversation)
                    if let replaced = moments.first(where: { $0.run == run }) {
                        caused = [replaced]
                    } else {
                        let asked = rows.filter { $0.replayShape.role == "user" && exchanges.exchange($0) == run }
                        guard !held.contains(run), let first = asked.first, let at = first.recordedDate,
                              link.message == nil || first.savedMessageID == link.message,
                              cut == nil || asked.allSatisfy({ Self.stands($0.recordedDate ?? .distantFuture, before: cut) }) else { continue }
                        let others = MomentProvenance(asked).others(than: owner)
                        guard others.isSubset(of: company.trusted(among: others)) else { continue }
                        units.append(Unit(conversation: conversation, index: 0, rows: asked.map { $0.addressed(member.address) }, at: at, settled: at))
                        continue
                    }
                }
                let taken = caused.filter { moment in
                    guard held.isDisjoint(with: moment.runs), Self.stands(moment.at, before: cut) else { return false }
                    guard let id = link?.message else { return true }
                    return moment.rows.contains { $0.savedMessageID == id }
                }
                units += try self.units(taken, of: member, whole: true, among: &company)
            } catch is Unreadable { continue }
        }
        var kept: [Unit] = [], width = 0
        for unit in Unit.inOrder(units).reversed() {
            width += try unit.width
            guard kept.isEmpty || width <= Self.besideReach else { break }
            kept.append(unit)
        }
        return Unit.inOrder(kept)
    }

    func settled(since lineage: Lineage, besides met: Set<String>, reader: SessionHistoryReader,
                 in destination: String?, asking: String?) async throws -> Meeting {
        var questions: [HistoryChatMessage] = []
        var units: [Unit] = [], told: Set<String> = [], company = Company(dataRoot)
        for member in members where destination == nil || member.id == destination {
            try Task.checkCancellation()
            let seen = lineage.saw[member.id]
            if let seen, let stamp = seen.stamp, stamp == self.stamp(of: member) { continue }
            do {
                guard let other = try await transcript(of: member, reader: reader), let standing = other.value else { continue }
                let known = lineage.runs.union(met).union(told)
                let start = units.count
                var news: [SettledMoment] = []
                for moment in try standing.moments where known.isDisjoint(with: moment.runs) {
                    if let seen, !seen.opening.isEmpty, moment.rows.contains(where: seen.presented) {
                        units += try self.units([moment], of: member, whole: true, among: &company)
                    } else if seen?.lacks(moment) != false { news.append(moment) }
                }
                let addressed = destination != nil || member.id == asking
                units += try self.units(news, of: member, whole: addressed, among: &company)
                for unit in units[start...] { told.formUnion(unit.runs) }
                if addressed {
                    if let missing = standing.replay.missing { throw missing }
                    questions = unanswered(in: standing, since: seen, besides: known.union(told), among: &company).map { $0.addressed(member.address) }
                }
            } catch is Unreadable where destination == nil { continue }
        }
        let rows = Unit.inOrder(units).flatMap { unit -> [HistoryChatMessage] in
            guard let seen = lineage.saw[unit.conversation], !seen.opening.isEmpty else { return unit.rows }
            return unit.rows.filter { !seen.presented($0) }
        }
        let shown = destination == nil ? rows : rows.filter { row in
            (row.role == "assistant" || row.role == "user") && !row.replayShape.isTool && !row.isCard
        }
        return Meeting(runs: told, rows: shown, unanswered: questions)
    }

    private func transcript(of member: Member, reader: SessionHistoryReader) async throws -> StandingTranscripts.Reading? {
        let read = try await Self.transcript(member.id, reader: reader)
        guard read.value == nil else { return read }
        guard !member.holdsMessages else {
            throw Unreadable(conversation: member.id, cause: Unrecorded(
                errorDescription: "The conversation list records messages for it, but its transcript is missing."))
        }
        return nil
    }
}
