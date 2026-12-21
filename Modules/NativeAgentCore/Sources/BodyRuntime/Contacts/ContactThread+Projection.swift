import Foundation
import Synchronization
import NativeAgentCore
import SenseCore
import PersistenceCore
import NativeAgentShared
import MindCore
// Blueprint: | `ContactThread+Projection.swift` | Project exact contact transcripts and dispatch typed contact entries |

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
        try mergedTranscript(dataRoot: dataRoot, owner: owner, tailBytes: tailBytes, identity: identity, transcripts: transcripts).lines
    }

    struct Transcript: Sendable {
        var lines: [Line]
        var withheldSends: Set<String?> = []
        var withheldAnswers: Set<String?> = []
    }

    static func mergedTranscript(dataRoot: URL, owner: String, tailBytes: Int? = nil, identity: AgentContactIdentity,
                                 transcripts: [(String, URL)]? = nil) throws -> Transcript {
        let owners = identity.owners(owner)
        var seen: Set<String> = []
        var result = Transcript(lines: [])
        for door in owners {
            let snapshot = try transcript(dataRoot: dataRoot, owner: door, tailBytes: tailBytes, transcripts: transcripts)
            result.withheldSends.formUnion(snapshot.withheldSends)
            result.withheldAnswers.formUnion(snapshot.withheldAnswers)
            result.lines += snapshot.lines.map { line in
                var line = line
                if owners.count > 1 { line.door = line.source.flatMap { identity.doors[$0] } }
                return line
            }
        }
        result.lines = result.lines.sorted { $0.at < $1.at }.filter { seen.insert($0.id).inserted }
        return result
    }

    public static func lines(dataRoot: URL, owner: String, tailBytes: Int? = nil, transcripts: [(String, URL)]? = nil) throws -> [Line] {
        try transcript(dataRoot: dataRoot, owner: owner, tailBytes: tailBytes, transcripts: transcripts).lines
    }

    private struct TranscriptKey: Hashable, Sendable {
        let dataRoot: URL
        let owner: String
        let tailBytes: Int?
        let plan: [String]
        let finalRuns: [String]
    }

    private static let projectedTranscripts = StampedMemo<TranscriptKey, Transcript>(capacity: 128)

    private static func transcript(dataRoot: URL, owner: String, tailBytes: Int?, transcripts: [(String, URL)]?) throws -> Transcript {
        let ownerPrefix = prefix(owner: owner)
        let plan = try transcripts?.filter { $0.0.hasPrefix(ownerPrefix) }
            ?? ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, prefix: ownerPrefix,
                archived: tailBytes == nil ? ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot) : [:])
        let files = plan.map(\.1)
        let allFinalRuns = try ContactReplyReads.finalRunsBySession(dataRoot)
        let ownerRuns = plan.map { session, _ -> String in
            let native = String(decoding: session.utf8, as: UTF8.self)
            return (allFinalRuns[native] ?? []).sorted().joined(separator: "\u{1e}")
        }
        let key = TranscriptKey(
            dataRoot: dataRoot,
            owner: owner,
            tailBytes: tailBytes,
            plan: plan.map { $0.0 + "\u{1f}" + $0.1.path },
            finalRuns: ownerRuns
        )
        return try projectedTranscripts.value(for: key, stamps: { files.map(SnapshotTailOpLog.fileStamp) }) {
            try projectTranscript(
                dataRoot: dataRoot, owner: owner, tailBytes: tailBytes, transcripts: transcripts, plan: plan, finalRuns: allFinalRuns
            )
        }
    }

    private static func projectTranscript(dataRoot: URL, owner: String, tailBytes: Int?, transcripts: [(String, URL)]?,
                                          plan: [(String, URL)], finalRuns: [String: Set<String>]) throws -> Transcript {
        let rootKey = dataRoot.path
        let liveMessagesPrefix = dataRoot.appendingPathComponent("chat/messages", isDirectory: true).standardizedFileURL.path + "/"
        let listed = Set((transcripts ?? plan).map(\.1))
        cache.withLock { roots in
            guard var entries = roots[rootKey] else { return }
            var changed = false
            for (file, entry) in entries {
                let outsideLive = tailBytes != nil && !file.standardizedFileURL.path.hasPrefix(liveMessagesPrefix)
                let keep = outsideLive || listed.contains(file) || (transcripts == nil && entry.owner != owner)
                if !keep {
                    entries.removeValue(forKey: file)
                    changed = true
                }
            }
            if changed { roots[rootKey] = entries.isEmpty ? nil : entries }
        }
        let sessions = try plan.map { session, file -> (String, [Line]) in
            let nativeSession = String(decoding: session.utf8, as: UTF8.self)
            let stamp = SnapshotTailOpLog.fileStamp(file)
            let held = cache.withLock { $0[rootKey]?[file]?.byTail[tailBytes] }
            if let stamp, case .present = stamp, let held, held.stamp == stamp {
                return (nativeSession, held.parsed.lines)
            }
            var parsed: ParsedLines
            if tailBytes == nil, let held, let start = held.parsed.end,
               case .present(let device, let inode, let size, _, _, _, _)? = stamp,
               case .present(let oldDevice, let oldInode, let oldSize, _, _, _, _) = held.stamp,
               device == oldDevice, inode == oldInode, size > oldSize {
                parsed = try parsedLines(file, tailBytes: nil, after: start)
                parsed.lines = held.parsed.lines + parsed.lines
            } else {
                parsed = try parsedLines(file, tailBytes: tailBytes, after: 0)
            }
            if let stamp, case .present = stamp {
                cache.withLock { roots in
                    guard stamp == SnapshotTailOpLog.fileStamp(file) else { return }
                    roots[rootKey, default: [:]][file, default: ParsedFile(owner: owner)].byTail[tailBytes] = (stamp, parsed)
                }
            }
            return (nativeSession, parsed.lines)
        }
        let rows = sessions.flatMap { session, lines in
            let runs = finalRuns[session] ?? []
            return lines.map { row in
                var line = row
                line.fetched = line.mine && line.run.map(runs.contains) == true
                return line
            }
        }
        let lines = project(rows, style: .thread, thread: owner).sorted { $0.at < $1.at }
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

    private typealias ParsedLines = (lines: [Line], end: UInt64?)

    private struct ParsedFile: Sendable {
        let owner: String
        var byTail: [Int?: (stamp: SnapshotTailOpLog.FileStamp, parsed: ParsedLines)] = [:]
    }
    private static let cache = Mutex<[String: [URL: ParsedFile]]>([:])

    private static func parsedLines(_ file: URL, tailBytes: Int?, after start: UInt64) throws -> ParsedLines {
        let (text, end) = try read(file, tailBytes: tailBytes, after: start)
        let lines: [Line] = try splitTranscriptLines(text) { raw in
            guard case .object(let object) = try JSONValue.parse(Data(raw)) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path])
            }
            guard case .string(let role)? = object["role"], role == "user" || role == "assistant" else { return nil }
            guard case .string? = object["id"], case .string? = object["content"] else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path])
            }
            let line = Line(object, role: role)
            guard line.date != nil else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path]) }
            return line
        }
        return (lines, end)
    }

    private static func read(_ file: URL, tailBytes: Int?, after start: UInt64) throws -> (String, UInt64?) {
        guard tailBytes.map({ $0 > 0 }) ?? true else {
            throw CocoaError(.fileReadInvalidFileName, userInfo: [NSFilePathErrorKey: file.path])
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let offset = tailBytes.map { size > UInt64($0) ? size - UInt64($0) : 0 } ?? start
        var data = try read(handle, from: offset) ?? Data()
        if tailBytes != nil, offset > 0, let end = data.firstIndex(of: 0x0A) { data = data[data.index(after: end)...] }
        if let end = data.lastIndex(of: 0x0A) { data = data[..<data.index(after: end)] }
        else { data = Data() }
        let end = tailBytes == nil && data.dropLast().last != 0x0D ? offset + UInt64(data.count) : nil
        let decoded = start == 0 ? String(data: data, encoding: .utf8) : String(validating: data, as: UTF8.self)
        guard let text = decoded else {
            throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSFilePathErrorKey: file.path])
        }
        return (text, end)
    }

    public enum Entry: Sendable {
        case send(owner: String, conversation: String?, text: String, sendID: String, byPerson: Bool, turn: Turn)
        case reply(owner: String, conversation: String?, name: String, text: String, replyID: String, at: Date, from: String,
                   steeredBy: [String], attribution: MessageAttribution)
        case state(owner: String, conversation: String?, sendID: String, status: String)

        var owner: String {
            switch self {
            case .send(let owner, _, _, _, _, _), .reply(let owner, _, _, _, _, _, _, _, _), .state(let owner, _, _, _): owner
            }
        }

        public var session: String {
            switch self {
            case .send(let owner, let conversation, _, _, _, _), .reply(let owner, let conversation, _, _, _, _, _, _, _),
                 .state(let owner, let conversation, _, _): ContactThread.session(owner: owner, conversation: conversation)
            }
        }
    }

    public static func write(_ entry: Entry, dataRoot: URL) async {
        let session = entry.session
        let key = switch entry {
        case .send(_, _, _, let id, _, _): "send:" + id
        case .state(_, _, let id, let status): "state:\(status.utf8.count):\(status):\(id)"
        case .reply(_, _, _, _, let id, _, _, _, _): "reply:" + id
        }
        let operation = "contacts.thread_append:\(session.utf8.count):\(session):\(key)"
        do {
            try await attempt(entry, dataRoot: dataRoot)
            await RepairOwed.settle(dataRoot, operation: operation,
                evidence: .init(source: "attempt", id: UUID().uuidString.lowercased())).value
        } catch {
            await RepairOwed.owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .act,
                operation: operation,
                owner: dataRoot.appendingPathComponent("chat/messages/\(session).jsonl").path,
                words: "A message with \(entry.owner) was kept in its send record but not saved to its conversation: \(error.localizedDescription)").value
        }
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
        case let .state(_, _, sendID, status):
            if try await !TurnRunner.recordAgentConversationSendState(dataRoot: dataRoot, sessionID: entry.session,
                sendID: sendID, status: status) {
                throw AgentConversationStore.Failure(message: "Send \(sendID) has no transcript row in \(entry.session) for its \(status) state.")
            }
        case let .reply(owner, _, name, text, replyID, at, from, steeredBy, attribution):
            guard from.hasPrefix("peer:") else {
                throw AgentConversationStore.Failure(message: "A reply copy needs the attested door that said it; \(from) is not one.")
            }
            var origin = ChatMessageOrigin(surface: AgentBridgeSurface.id, agent: "agent", authored: .agent, replyTo: replyID)
            origin.peerSources = steeredBy
            let request = TurnRequest(
                message: AgentContacts.savedReply(owner: owner, name: name, text: text),
                sessionID: entry.session, surface: AgentBridgeSurface.id,
                envelope: TurnEnvelope(surface: AgentBridgeSurface.id, agent: "peer", verifiedUserId: String(from.dropFirst(5)),
                                       commandSignatureVerified: true, declaredRemote: true),
                origin: origin, attribution: attribution, threadKind: .agent)
            var turn = request.turn(dataRoot: dataRoot)
            turn.rows.importedMessageCreatedAt = NativeTimestampFormat.fractionalZulu(at)
            _ = try await engine.chatClient(profile: .bridge).enqueueUserMessage(message: request.message,
                sessionId: request.sessionID, persona: request.persona, surface: request.surface,
                attachments: request.attachments, awaitingConsumption: false, turn: turn)
        }
    }
}
