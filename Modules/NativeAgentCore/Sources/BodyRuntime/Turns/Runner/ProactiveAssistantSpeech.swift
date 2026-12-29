import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore

// Blueprint: | `ProactiveAssistantSpeech.swift` | `speakProactively`; Locked deduplicated speech and destination reconciliation |

public enum ProactiveSpeechCaller: String, Sendable, CaseIterable, Equatable {
    case inboxCard = "morning_brief"
    case reachOut = "reach_out"
}

public enum ProactiveSpeechOutcome: Sendable, Equatable {
    case posted(sessionId: String, messageRunId: String, messageId: String)
    case duplicate(sessionId: String, messageRunId: String, messageId: String)
}

public enum ProactiveSpeechError: Error, LocalizedError {
    case duplicateDestinationUnavailable
    case damagedState

    public var errorDescription: String? {
        switch self {
        case .duplicateDestinationUnavailable:
            return "This message was already claimed. Its original conversation could not be found, so it will not be posted again."
        case .damagedState:
            return "Proactive speech state is malformed. Its bytes were preserved; posting could not proceed."
        }
    }
}

struct ProactiveSpeechClaim: Sendable, Equatable {
    var recentKeys: [String]
    var destinations: [String: Destination]

    struct Destination: Sendable, Equatable {
        let sessionId: String
        let runId: String
        var jsonValue: JSONValue {
            .object(["sessionId": .string(sessionId), "runId": .string(runId)])
        }
    }

    static let recentKeyCap = 16

    var jsonValue: JSONValue {
        .object([
            "recentKeys": .array(recentKeys.map { .string($0) }),
            "destinations": .object(destinations.mapValues { $0.jsonValue }),
        ])
    }

    init(recentKeys: [String], destinations: [String: Destination] = [:]) {
        self.recentKeys = recentKeys
        self.destinations = destinations
    }

    init(_ value: JSONValue) throws {
        guard case .object(let object) = value,
              case .array(let keys)? = object["recentKeys"] else { throw ProactiveSpeechError.damagedState }
        let savedKeys = try keys.map {
            guard case .string(let key) = $0, !key.isEmpty else { throw ProactiveSpeechError.damagedState }
            return key
        }
        guard Set(savedKeys).count == savedKeys.count,
              case .object(let rows)? = object["destinations"], Set(rows.keys) == Set(savedKeys) else {
            throw ProactiveSpeechError.damagedState
        }
        self.recentKeys = []
        self.destinations = [:]
        for savedKey in savedKeys {
            guard case .object(let row)? = rows[savedKey], case .string(let sessionId)? = row["sessionId"],
                  NativeAgentChatSessionID.normalizedPathComponent(sessionId) == sessionId,
                  case .string(let runId)? = row["runId"], !runId.isEmpty else { throw ProactiveSpeechError.damagedState }
            let key = Self.storageKey(savedKey, sessionId: sessionId)
            if savedKey.hasPrefix("chat.post@") {
                let fields = savedKey.split(separator: ":", maxSplits: 1)
                guard fields.count == 2, fields[1] == sessionId else { throw ProactiveSpeechError.damagedState }
            }
            guard destinations[key] == nil else { throw ProactiveSpeechError.damagedState }
            recentKeys.append(key)
            destinations[key] = Destination(sessionId: sessionId, runId: runId)
        }
    }

    static func storageKey(_ idempotencyKey: String, sessionId: String) -> String {
        guard idempotencyKey.hasPrefix("chat.post:") else { return idempotencyKey }
        return "chat.post@" + Data(idempotencyKey.utf8).base64EncodedString() + ":" + sessionId
    }

    func appending(key: String, sessionId: String, runId: String) -> ProactiveSpeechClaim {
        var keys = recentKeys.filter { $0 != key }
        keys.append(key)
        if keys.count > Self.recentKeyCap {
            keys.removeFirst(keys.count - Self.recentKeyCap)
        }
        var destinations = destinations.filter { keys.contains($0.key) }
        destinations[key] = Destination(sessionId: sessionId, runId: runId)
        return ProactiveSpeechClaim(recentKeys: keys, destinations: destinations)
    }
}

enum ProactiveSpeechState {
    static func rows(_ value: JSONValue) throws -> [String: JSONValue] {
        guard case .object(let rows) = value else { throw ProactiveSpeechError.damagedState }
        for row in rows.values { _ = try ProactiveSpeechClaim(row) }
        return rows
    }

    static func path(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("proactive_speech.json")
    }

}

extension TurnRunner {
    struct CrossedPost: Error {
        let words: [String]
    }

    public nonisolated static func proactiveSpeechIdempotencyKey(
        scope: String,
        content: String
    ) -> String {
        let hash = StableHash.fnv1a64(content.trimmingCharacters(in: .whitespacesAndNewlines))
        return "\(scope.trimmingCharacters(in: .whitespacesAndNewlines))#\(String(hash, radix: 16))"
    }

    @discardableResult
    public func speakProactively(
        content: String,
        caller: ProactiveSpeechCaller,
        idempotencyKey: String,
        sessionId: String,
        attachments: [MultimodalAttachment] = [],
        meeting: Turn? = nil,
        turn: Turn
    ) async throws -> ProactiveSpeechOutcome {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ChatOrchestrationError.emptyMessage }
        let resolvedSession = try Self.resolveSessionId(sessionId)
        let claimKey = ProactiveSpeechClaim.storageKey(idempotencyKey, sessionId: resolvedSession)
        let statePath = ProactiveSpeechState.path(dataRoot: dataRoot)

        let speech = meeting.map { ChatTurnSteering.Speech(into: resolvedSession, from: $0) }
        defer { speech?.leave() }
        try await speech?.enter(stoppingAt: ChatCancelFlag.stop(on: turn))
        return try await DurableFiles.withFileLock(statePath) {
            let existing = try await DurableFiles.readJSON(statePath, ifMissing: .object([:]))
            var rows = try ProactiveSpeechState.rows(existing)
            let previous = try rows[caller.rawValue].map { try ProactiveSpeechClaim($0) }
            let destination: ProactiveSpeechClaim.Destination
            let claim: JSONValue?
            if let previous, previous.recentKeys.contains(claimKey) {
                guard let recorded = previous.destinations[claimKey] else {
                    throw ProactiveSpeechError.duplicateDestinationUnavailable
                }
                let committed = try await Self.readProactiveSpeechCommitment(
                    dataRoot: dataRoot, sessionId: recorded.sessionId
                ) { row in
                    guard row.savedRunID == recorded.runId, row.row.savedSource == caller.rawValue else { return false }
                    return try row.opened()["metadata"]?.objectValue?["proactiveSpeechIdempotencyKey"] == .string(idempotencyKey)
                }
                if let committed { return .duplicate(sessionId: recorded.sessionId, messageRunId: recorded.runId, messageId: committed) }
                destination = recorded
                claim = nil
            } else {
                destination = .init(sessionId: resolvedSession, runId: UUID().uuidString)
                let next = (previous ?? ProactiveSpeechClaim(recentKeys: []))
                    .appending(key: claimKey, sessionId: destination.sessionId, runId: destination.runId)
                rows[caller.rawValue] = next.jsonValue
                claim = .object(rows)
            }
            let messageId = UUID().uuidString
            try await appendMessage(
                sessionId: destination.sessionId,
                role: "assistant",
                content: trimmed,
                runId: destination.runId,
                attachments: attachments,
                source: caller.rawValue,
                mechanicalRow: .attentionNotice,
                beforeAppend: {
                    if let meeting, let met = meeting[SessionStrand.Met.self] {
                        let news = try await met.read(meeting, in: destination.sessionId)
                        let words = try news.lines(in: turn.dataRoot)
                        if !words.isEmpty {
                            met.record(news)
                            throw CrossedPost(words: words)
                        }
                    }
                    if let claim { try await DurableFiles.writeJSON(claim, to: statePath) }
                },
                proactiveSpeechIdempotencyKey: idempotencyKey,
                messageId: messageId,
                turn: turn)
            turn[SessionStrand.Met.self]?.posted(destination.runId)
            return .posted(sessionId: destination.sessionId, messageRunId: destination.runId, messageId: messageId)
        }
    }

    static func reminderCopy(_ key: String, in session: String, dataRoot: URL) async throws -> String? {
        try await readProactiveSpeechCommitment(dataRoot: dataRoot, sessionId: session) { row in
            guard row.row.savedSource == ProactiveSpeechCaller.reachOut.rawValue else { return false }
            return try row.opened()["metadata"]?.objectValue?["proactiveSpeechIdempotencyKey"] == .string(key)
        }
    }

    private static func readProactiveSpeechCommitment(
        dataRoot: URL, sessionId: String, matches: @Sendable (HistoryChatMessage) throws -> Bool
    ) async throws -> String? {
        let path = DataRootPaths.liveTranscript(sessionId, in: dataRoot)
        return try await DurableFiles.withFileLock(path) {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: path.path)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return nil
            }
            let saved = try await StandingTranscripts.saved(at: path)
            if let match = try saved.rows.last(where: {
                try $0.role == "assistant" && $0.row.savedSession == sessionId && matches($0)
            }) {
                guard let message = match.savedMessageID else { throw ProactiveSpeechError.damagedState }
                return message
            }
            if let damage = saved.transcript?.replay.missing { throw damage }
            return nil
        }
    }

}
