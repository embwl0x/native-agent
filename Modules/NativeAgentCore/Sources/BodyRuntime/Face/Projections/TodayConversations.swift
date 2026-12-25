import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import os
// Blueprint: | `TodayConversations.swift` | Read revision-aware Today transcript and contact evidence |

struct TodayConversations: Sendable {
    private struct Builder: Sendable {
        let key: String
        let agent: String
        let peer: String?
        let at: Date
    }
    private struct Transcript: Sendable {
        var first: Date?
        var human: Date?
        var builders: [Builder] = []
        var issue: String?
        var stamp: SnapshotTailOpLog.FileStamp?
        var day: Date?
        var timeZoneID: String?
        var timeZoneOffset: Int?
        var hasFutureRow = false
    }
    private var sessions: [NativeAgentShared.ChatSession] = []
    private var openings: [String: ChatShellOpeningLine.OpeningLine] = [:]
    private var indexIssue: String?
    private var names: [String: String]?
    private var namesIssue: String?
    private var transcripts: [String: Transcript] = [:]

    var titles: [String: String] {
        Dictionary(sessions.compactMap { row in row.displayTitle.trimmedNonEmpty.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    mutating func read(_ changes: Set<TodayChange>, engine: NativeAgentEngine,
                       arm: @Sendable ([String]) async -> Void) async throws -> TodaySource {
        let all = changes.contains(.all)
        var changed = Set(changes.compactMap { change -> String? in
            if case .transcript(let id) = change { return id }
            return nil
        })
        if all { transcripts.removeAll() }
        if all || changes.contains(.index) {
            do {
                let path = DataRootPaths.chatSessionIndex(in: engine.dataRoot)
                let current = try await DurableFiles.withFileLock(path) {
                    try ChatSessionIndexFile.loadObjectRowsForMutation(at: path).map(NativeAgentShared.ChatSession.init(row:))
                }
                let previous = Dictionary(sessions.map { ($0.id, ChatShellOpeningLine.revision(for: $0)) },
                                          uniquingKeysWith: { first, _ in first })
                for row in current where previous[row.id] != ChatShellOpeningLine.revision(for: row) { changed.insert(row.id) }
                sessions = current
                openings = await engine.transcripts.openingLines.reading
                indexIssue = nil
            } catch is CancellationError { throw CancellationError() }
            catch { indexIssue = "I can't read our conversations right now: " + error.localizedDescription }
        }
        if all || changes.contains(.contacts) {
            do {
                names = Dictionary(try AgentPeerStore(dataRoot: engine.dataRoot).list().map { ($0.id, $0.name) },
                                   uniquingKeysWith: { first, _ in first })
                namesIssue = nil
            } catch { namesIssue = "Collaboration names unavailable: " + error.localizedDescription }
        }
        let watchedSessions = WorkOverviewRead.todaySessionIDs(sessions)
        if all || changes.contains(.index) {
            let selected = Set(watchedSessions)
            transcripts = transcripts.filter { selected.contains($0.key) }
            await arm(watchedSessions)
        }
        let calendar = Calendar.autoupdatingCurrent
        for id in watchedSessions where changed.contains(id) || transcripts[id] == nil {
            try Task.checkCancellation()
            guard NativeAgentChatSessionID.normalizedPathComponent(id) == id else {
                transcripts[id] = Transcript(issue: "Transcript \(id): invalid conversation identity.")
                continue
            }
            do {
                let path = engine.dataRoot.appendingPathComponent("chat/messages/\(id).jsonl")
                let currentStamp = ContactThread.regularFileRevision(at: path)
                let checkNow = Date()
                let checkTZ = TimeZone.autoupdatingCurrent
                if !all, let currentStamp, let existing = transcripts[id], existing.issue == nil,
                   !existing.hasFutureRow, existing.stamp == currentStamp,
                   let day = existing.day, day <= checkNow, calendar.isDate(day, inSameDayAs: checkNow),
                   existing.timeZoneID == checkTZ.identifier,
                   existing.timeZoneOffset == checkTZ.secondsFromGMT(for: checkNow) {
                    _ = try DataRootLife.current(in: engine.dataRoot)
                    continue
                }
                let began = ContinuousClock.now
                let readNow = Date(), today = calendar.startOfDay(for: readNow)
                let reading = try await engine.transcripts.savedMessages(in: id) {
                    !$0.row.line.isWorkCopy && ($0.recordedDate.map { $0 >= today } ?? false)
                }
                let readTZ = TimeZone.autoupdatingCurrent
                var next = Self.evidence(reading, session: id, now: readNow, calendar: calendar)
                if let currentStamp, ContactThread.regularFileRevision(at: path) == currentStamp {
                    next.stamp = currentStamp
                    next.day = readNow
                    next.timeZoneID = readTZ.identifier
                    next.timeZoneOffset = readTZ.secondsFromGMT(for: readNow)
                }
                transcripts[id] = next
                ModuleLog.app("[today-source] feed=transcript duration=\(began.duration(to: .now))", level: .debug)
            } catch is CancellationError { throw CancellationError() }
            catch {
                var retained = transcripts[id] ?? Transcript()
                retained.issue = "Transcript \(id): " + error.localizedDescription
                retained.stamp = nil
                transcripts[id] = retained
            }
        }
        return source()
    }

    private static func evidence(_ messages: [ChatMessage], session: String, now: Date, calendar: Calendar) -> Transcript {
        var result = Transcript()
        for message in messages {
            guard message.sessionId == nil || message.sessionId == session,
                  let at = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(message.createdAt) else { continue }
            if at > now {
                result.hasFutureRow = true
                continue
            }
            guard calendar.isDate(at, inSameDayAs: now) else { continue }
            if result.first == nil { result.first = at }
            let provenance = SessionMessageProvenance.make(role: message.role, source: message.source,
                hasEnvelope: message.metadata?.envelope != nil, surface: message.metadata?.envelope?.surface,
                agent: message.metadata?.envelope?.agent)
            if result.human == nil, provenance?.isHuman == true { result.human = at }
            guard message.role == "user", !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let origin = message.metadata?.origin, let surface = origin.surface, PeerTurnEffectPolicy.isPeerBridge(surface: surface),
                  let agent = origin.agent?.trimmingCharacters(in: .whitespacesAndNewlines), !agent.isEmpty else { continue }
            let sourced = Set(([agent] + (origin.peerSources ?? [])).filter { $0.hasPrefix("peer:") })
            let peer = message.metadata?.envelope?.verifiedUserId
                ?? (sourced.count == 1 ? sourced.first.map { String($0.dropFirst(5)) } : nil)
            result.builders.append(Builder(key: "builder:" + session + ":" + message.id, agent: agent, peer: peer, at: at))
        }
        return result
    }

    private func source() -> TodaySource {
        var source = TodaySource()
        if let indexIssue { source.unavailable.append(indexIssue) }
        if let namesIssue { source.unavailable.append(namesIssue) }
        source.input["sourceStates"] = .object([
            "conversations": .string(indexIssue != nil ? "unavailable" : sessions.isEmpty ? "empty" : "available")
        ])
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        var conversations: [JSONValue] = [], builders: [JSONValue] = []
        for session in sessions {
            if let issue = openings[session.id]?.issue { source.unavailable.append("Conversation \(session.id): " + issue) }
            if (session.messageCount ?? 0) > 0,
               let end = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(session.updatedAt ?? session.createdAt),
               calendar.isDate(end, inSameDayAs: now), !ChatShellConversationRow.isWorking(session),
               !ChatShellConversationRow.isAgentOwn(session, reading: openings) {
                let surface = ChatShellConversationRow.surface(for: session)
                let began = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(session.createdAt) ?? end
                let reading = transcripts[session.id]
                let start = reading?.human ?? reading?.first ?? (calendar.isDate(began, inSameDayAs: now) ? began : nil)
                let key = "conversation:" + session.id
                source.keys[key] = .object(["open": .string("chat:" + session.id)])
                conversations.append(.object(["key": .string(key), "surface": .string(surface),
                    "at": .double((start ?? end).timeIntervalSince1970),
                    "start": start.map { .double($0.timeIntervalSince1970) } ?? .null, "end": .double(end.timeIntervalSince1970)]))
            }
        }
        for (id, reading) in transcripts.sorted(by: { $0.key < $1.key }) {
            if let issue = reading.issue { source.unavailable.append(issue) }
            guard namesIssue == nil, let names else { continue }
            for builder in reading.builders {
                let display = builder.peer.flatMap { names[$0] }
                    ?? (builder.peer == nil && builder.agent != "agent" ? TodayWords.capitalizedFirst(builder.agent) : "another agent")
                source.keys[builder.key] = .object(["open": .string("chat:" + id)])
                builders.append(.object(["key": .string(builder.key), "session": .string(id),
                    "agent": .string(TodayWords.line(display, limit: 80)), "at": .double(builder.at.timeIntervalSince1970)]))
            }
        }
        func ordered(_ rows: [JSONValue]) -> JSONValue {
            .array(rows.sorted { ($0.objectValue?["key"]?.stringValue ?? "") < ($1.objectValue?["key"]?.stringValue ?? "") })
        }
        source.input["conversations"] = ordered(conversations)
        source.input["builders"] = ordered(builders)
        return source
    }
}
