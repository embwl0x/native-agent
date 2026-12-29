import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
import NativeAgentShared
import MindCore
// Blueprint: | `ContactThread+Projection.swift` | Project contact threads from their conversations as they stand, a line without a readable time kept in its written place, each view a run showed carried by that run's own last words, or by the message that started it while it has none, never by another run's; the newest lines read back only as far as the sends asked for, or as one unbroken page of them that no unread file could add to; and dispatch typed contact entries |

public typealias ContactThread = SenseCore.ContactThread

extension ContactThread {
    public static func prefix(owner: String) -> String { ChatSessionRetention.contactSessionPrefix(owner: owner) }

    public static func isMessageID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    public static func session(owner: String) -> String { session(owner: owner, conversation: nil) }

    public static func session(owner: String, conversation: String?) -> String {
        prefix(owner: owner) + (ContactCaller.held(conversation, peer: owner) ?? ContactCaller.shared(peer: owner))
    }

    public static func mergedLines(dataRoot: URL, owner: String, tailBytes: Int? = nil, identity: AgentContactIdentity,
                                   transcripts: [(String, URL)]? = nil) throws -> [Line] {
        try mergedTranscript(read: ContactTranscriptRead(dataRoot, doors: identity.doors), owners: identity.owners(owner),
                             tailBytes: tailBytes, transcripts: transcripts).lines
    }

    struct Transcript: Sendable {
        var lines: [Line]
        var withheldSends: Set<String?> = []
        var withheldAnswers: Set<String?> = []
    }

    static func mergedTranscript(dataRoot: URL, owner: String, tailBytes: Int? = nil, identity: AgentContactIdentity,
                                 transcripts: [(String, URL)]? = nil) throws -> Transcript {
        try mergedTranscript(read: ContactTranscriptRead(dataRoot, doors: identity.doors), owners: identity.transcriptOwners(owner),
                             tailBytes: tailBytes, transcripts: transcripts)
    }

    static func mergedTranscript(read: ContactTranscriptRead, owners: [String], tailBytes: Int? = nil,
                                 transcripts: [(String, URL)]?) throws -> Transcript {
        var seen: Set<String> = []
        var result = Transcript(lines: [])
        for door in owners {
            let snapshot = try transcript(read: read, owner: door, tailBytes: tailBytes, transcripts: transcripts)
            result.withheldSends.formUnion(snapshot.withheldSends)
            result.withheldAnswers.formUnion(snapshot.withheldAnswers)
            result.lines += snapshot.lines.map { line in
                var line = line
                if owners.count > 1 { line.door = line.source.flatMap { read.doors[$0] } }
                return line
            }
        }
        result.lines = inOrder(result.lines).filter { seen.insert($0.id).inserted }
        return result
    }

    static func newestLines(read: ContactTranscriptRead, owners: [String], reaching sends: Set<String>,
                            transcripts: [(String, URL)]) throws -> [Line] {
        let longest = transcripts.compactMap { file -> Int64? in
            guard case .present(_, _, let size, _, _, _, _) = SnapshotTailOpLog.fileStamp(file.1) else { return nil }
            return size
        }.max() ?? 0
        var newest = 64 * 1024
        while true {
            let lines = try mergedTranscript(read: read, owners: owners, tailBytes: newest, transcripts: transcripts).lines
            if !lines.isEmpty, sends.isSubset(of: Set(lines.compactMap { $0.mine ? $0.sendID : nil })) { return lines }
            guard newest < longest else {
                let all = try read.entries(owners, archives: true).map(\.file)
                return try mergedTranscript(read: read, owners: owners, transcripts: all).lines
            }
            newest *= 8
        }
    }

    static func newestPage(of count: Int, read: ContactTranscriptRead, owners: [String], reaching sends: Set<String>,
                           transcripts: [(String, URL)], counting: (Line) -> Bool = { _ in true }) throws -> (lines: [Line], isWhole: Bool) {
        let files = try transcripts.compactMap { file -> (file: (String, URL), size: Int, at: Date)? in
            switch SnapshotTailOpLog.fileStamp(file.1) {
            case .present(_, _, let size, let seconds, _, _, _):
                return (file, Int(size), Date(timeIntervalSince1970: TimeInterval(seconds + 1)))
            case .absent: return nil
            case nil: throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: file.1.path])
            }
        }.sorted { $0.at > $1.at }
        func projectPage(_ some: [(String, URL)], _ newest: Int) throws -> [Line] {
            try mergedTranscript(read: read, owners: owners, tailBytes: newest, transcripts: some).lines
        }
        var newest = 64 * 1024, wanted = count
        while true {
            var opened: [(String, URL)] = [], said: [Date] = [], reached: [String: Date] = [:]
            var floor = Date.distantPast, isWhole = true, first: [Line] = []
            for (file, size, at) in files {
                if said.count >= wanted, reached.count == sends.count,
                   at < min(said.sorted(by: >)[wanted - 1], reached.values.min() ?? .distantFuture) {
                    (floor, isWhole) = (max(floor, at), false)
                    break
                }
                opened.append(file)
                let lines = try projectPage([file], newest)
                if opened.count == 1 { first = lines }
                said += lines.compactMap { counting($0) ? $0.at : nil }
                for line in lines where line.mine {
                    if let send = line.sendID, sends.contains(send) { reached[send] = line.at }
                }
                if size > newest { (floor, isWhole) = (max(floor, lines.first?.at ?? .distantFuture), false) }
            }
            let merged = if opened.count == 1 { first } else { try projectPage(opened, newest) }
            let page = isWhole ? merged : merged.filter { $0.at >= floor }
            if isWhole || page.count(where: counting) >= count && sends.isSubset(of: page.compactMap { $0.mine ? $0.sendID : nil }) { return (page, isWhole) }
            (newest, wanted) = (newest * 8, wanted * 8)
        }
    }

    static func lines(dataRoot: URL, owner: String, reaching sends: Set<String>) throws -> [Line] {
        let read = ContactTranscriptRead(dataRoot, prefix: prefix(owner: owner))
        return try newestLines(read: read, owners: [owner], reaching: sends, transcripts: read.entries([owner], archives: false).map(\.file))
    }

    public static func lines(dataRoot: URL, owner: String, tailBytes: Int? = nil, transcripts: [(String, URL)]? = nil) throws -> [Line] {
        let read = ContactTranscriptRead(dataRoot)
        return try transcript(read: read, owner: owner, tailBytes: tailBytes, transcripts: transcripts).lines
    }

    static func inOrder(_ lines: [Line]) -> [Line] {
        lines.sorted { $0.at < $1.at }
    }

    private static func placed(_ lines: inout [Line]) {
        guard lines.contains(where: { $0.date == nil }) else { return }
        var last = lines.lazy.compactMap(\.date).first
        for index in lines.indices {
            if let date = lines[index].date { last = date } else { lines[index].place = last }
        }
    }

    private static func damaged(_ file: URL, _ code: CocoaError.Code = .fileReadCorruptFile) -> CocoaError {
        CocoaError(code, userInfo: [NSFilePathErrorKey: file.path,
            NSLocalizedDescriptionKey: "The conversation file \(file.path) has a line that can’t be read."])
    }

    private struct Shown {
        let session: String
        let run: String?
        let views: [ShownView]
    }

    private static func place(_ shown: [Shown], in lines: inout [Line]) {
        guard !shown.isEmpty else { return }
        var said: [[String]: Int] = [:], started: [[String]: Int] = [:]
        for (index, line) in lines.enumerated() {
            guard let session = line.session, let run = line.run else { continue }
            if line.mine { said[[session, run]] = index } else if started[[session, run]] == nil { started[[session, run]] = index }
        }
        for show in shown {
            guard let run = show.run, let index = said[[show.session, run]] ?? started[[show.session, run]] else { continue }
            lines[index].views += show.views
        }
    }

    private static func transcript(read: ContactTranscriptRead, owner: String, tailBytes: Int?, transcripts: [(String, URL)]?) throws -> Transcript {
        guard tailBytes.map({ $0 > 0 }) ?? true else { throw CocoaError(.fileReadInvalidFileName) }
        let ownerPrefix = prefix(owner: owner)
        let plan = try transcripts?.filter { $0.0.hasPrefix(ownerPrefix) }
            ?? ChatSessionRetention.transcriptFiles(dataRoot: read.root, prefix: ownerPrefix,
                archived: tailBytes == nil ? ChatSessionRetention.archivedTranscripts(dataRoot: read.root) : [:])
        try read.cover(plan)
        let projected = try plan.map { name, file -> (lines: [Line], shown: [Shown]) in
            let session = String(decoding: name.utf8, as: UTF8.self), runs = read.runs[session] ?? []
            var lines: [Line] = [], shown: [Shown] = []
            for saved in try StandingTranscripts.lines(session, at: file, newest: tailBytes) where saved.closed {
                switch saved.fault?.kind {
                case .unreadable: throw damaged(file, .fileReadInapplicableStringEncoding)
                case .blank, .malformed, .loose: throw damaged(file)
                case nil, .empty, .misshapen: break
                }
                guard let row = saved.row else { continue }
                if !row.row.views.isEmpty { shown.append(Shown(session: session, run: row.row.line.run, views: row.row.views)) }
                guard ["user", "assistant"].contains(row.role) else { continue }
                guard row.row.id != nil, row.row.hasWords else { throw damaged(file) }
                var line = try row.row.speechLine()
                line.fetched = line.mine && line.run.map(runs.contains) == true
                line.session = session
                lines.append(line)
            }
            placed(&lines)
            return (lines, shown)
        }
        let rows = projected.flatMap { $0.lines }
        var lines = inOrder(project(rows, thread: owner))
        place(projected.flatMap { $0.shown }, in: &lines)
        let sends = Set(lines.compactMap(\.sendID)), answers = Set(lines.compactMap(\.answers))
        var withheldSends: Set<String?> = [], withheldAnswers: Set<String?> = []
        for row in rows {
            if let id = row.sendID, !sends.contains(id) { withheldSends.insert(id) }
            if let id = row.answers, !answers.contains(id) { withheldAnswers.insert(id) }
            if row.provenanceFailure != nil {
                if row.mine, row.sendID == nil { withheldSends.insert(nil) }
                if !row.mine, row.answers == nil { withheldAnswers.insert(nil) }
            }
        }
        return Transcript(lines: lines, withheldSends: withheldSends, withheldAnswers: withheldAnswers)
    }

    public enum Entry: Sendable {
        case send(owner: String, conversation: String?, text: String, sendID: String, byPerson: Bool, turn: Turn)
        case reply(owner: String, conversation: String?, frame: FramedReply, replyID: String, at: Date, from: String,
                   steeredBy: [String], attribution: MessageAttribution)

        var owner: String {
            switch self {
            case .send(let owner, _, _, _, _, _), .reply(let owner, _, _, _, _, _, _, _): owner
            }
        }

        public var session: String {
            switch self {
            case .send(let owner, let conversation, _, _, _, _), .reply(let owner, let conversation, _, _, _, _, _, _):
                ContactThread.session(owner: owner, conversation: conversation)
            }
        }
    }

    public static func write(_ entry: Entry, dataRoot: URL) async {
        do { try await attempt(entry, dataRoot: dataRoot) }
        catch { nativeLog("A message with %@ stays in its send record; its conversation %@ could not take it: %@",
            entry.owner, entry.session, error.localizedDescription) }
    }

    public static func attempt(_ entry: Entry, dataRoot: URL) async throws {
        try await attempt(entry, dataRoot: dataRoot, engine: NativeAgentEngine.forRoot(dataRoot))
    }

    static func attempt(_ entry: Entry, dataRoot: URL, engine: NativeAgentEngine) async throws {
        let root = dataRoot.standardizedFileURL.resolvingSymlinksInPath().path
        guard engine.dataRoot.standardizedFileURL.resolvingSymlinksInPath().path == root else {
            throw AgentConversationStore.Failure(message: "That contact's conversation belongs to another app data root.")
        }
        if case let .send(_, _, _, _, _, turn) = entry, turn.dataRoot.standardizedFileURL.resolvingSymlinksInPath().path != root {
            throw AgentConversationStore.Failure(message: "That contact's send belongs to another app data root.")
        }
        try await SessionConversation.declare(entry.session, kind: .agent,
            title: entry.owner, source: "agent-bridge", dataRoot: dataRoot, createIfMissing: false)
        switch entry {
        case let .send(_, _, text, sendID, byPerson, turn):
            try await engine.chatClient(profile: .bridge).appendAgentConversationSend(sessionID: entry.session,
                text: text, clientUserMessageID: sendID, byPerson: byPerson, turn: turn)
        case let .reply(_, _, frame, replyID, at, from, steeredBy, attribution):
            guard from.hasPrefix("peer:") else {
                throw AgentConversationStore.Failure(message: "A reply copy needs the attested door that said it; \(from) is not one.")
            }
            var origin = ChatMessageOrigin(surface: AgentBridgeSurface.id, agent: "agent", authored: .agent, replyTo: replyID)
            origin.peerSources = steeredBy
            var request = TurnRequest(
                message: frame.content,
                sessionID: entry.session, surface: AgentBridgeSurface.id,
                envelope: TurnEnvelope(surface: AgentBridgeSurface.id, agent: "peer", verifiedUserId: String(from.dropFirst(5)),
                                       commandSignatureVerified: true, declaredRemote: true),
                origin: origin, attribution: attribution, threadKind: .agent)
            request.contactFrame = frame
            var turn = request.turn(dataRoot: dataRoot)
            turn.rows.importedMessageCreatedAt = NativeTimestampFormat.fractionalZulu(at)
            _ = try await engine.chatClient(profile: .bridge).enqueueUserMessage(message: request.message,
                sessionId: request.sessionID, persona: request.persona, surface: request.surface,
                attachments: request.attachments, awaitingConsumption: false, turn: turn)
        }
    }
}
