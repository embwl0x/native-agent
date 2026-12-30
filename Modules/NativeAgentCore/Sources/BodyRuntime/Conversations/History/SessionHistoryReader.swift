import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `SessionHistoryReader.swift` | Read saved conversations: whole ones as they stand (`StandingTranscript`), the lines a check needs, and one line decoded on its own, preserving provenance and damage evidence |

public struct SessionHistoryReadStats: Sendable, Equatable {
    public let mode: String
    public let sourceBytes: Int64
    public let bytesRead: Int64
    public let linesRead: Int
    public let decodedCount: Int
    public let malformedRowCount: Int
    public let invalidShapeRowCount: Int
    public let damageEvidence: [String]
    public let rowsSinceUnread: Int?
    public let returnedCount: Int
    public let excludedByRunId: Int
    public let truncated: Bool

    public init(
        mode: String,
        sourceBytes: Int64 = 0,
        bytesRead: Int64 = 0,
        linesRead: Int = 0,
        decodedCount: Int = 0,
        malformedRowCount: Int = 0,
        invalidShapeRowCount: Int = 0,
        damageEvidence: [String] = [],
        rowsSinceUnread: Int? = nil,
        excludedByRunId: Int = 0,
        returnedCount: Int = 0,
        truncated: Bool = false
    ) {
        self.mode = mode
        self.sourceBytes = sourceBytes
        self.bytesRead = bytesRead
        self.linesRead = linesRead
        self.decodedCount = decodedCount
        self.malformedRowCount = malformedRowCount
        self.invalidShapeRowCount = invalidShapeRowCount
        self.damageEvidence = damageEvidence
        self.rowsSinceUnread = rowsSinceUnread
        self.excludedByRunId = excludedByRunId
        self.returnedCount = returnedCount
        self.truncated = truncated
    }
}

public struct SessionHistoryReadResult: Sendable {
    public let messages: [HistoryChatMessage]
    public let stats: SessionHistoryReadStats

    public init(messages: [HistoryChatMessage], stats: SessionHistoryReadStats) {
        self.messages = messages
        self.stats = stats
    }

    var missing: SessionTranscriptError? {
        let lines = stats.malformedRowCount + stats.invalidShapeRowCount
        guard lines > 0 else { return nil }
        return .init(errorDescription: "\(lines) of its saved lines do not read (\(stats.damageEvidence.joined(separator: "; "))); every other line is here.")
    }

    func retry(in session: String, through count: Int? = nil) -> ExchangeRuns.Retry? {
        guard let retry = ExchangeRuns.retry(messages, in: session, through: count), let first = retry.questions.first,
              stats.rowsSinceUnread.map({ $0 >= messages.count - first }) ?? true else { return nil }
        return retry
    }

    func question(before answer: String, heardBy run: String? = nil) -> HistoryChatMessage? {
        guard let session = messages.last?.session, let index = messages.lastIndex(where: { $0.savedMessageID == answer }),
              messages[(index + 1)...].allSatisfy({ row in
                  if row.role == "assistant" { return false }
                  guard row.role == "user" else { return true }
                  return run != nil && (row.facts["awaitingConsumption"] == .bool(true) || ExchangeLineage.Receipt(row.facts)?.run == run)
              }), let retry = retry(in: session, through: index + 1), retry.answer == index else { return nil }
        return retry.questions.first.map { messages[$0] }
    }
}

public actor SessionHistoryReader {
    package nonisolated let dataRoot: URL

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    public func messagesWithStats(
        forSessionId id: String,
        transcriptURL: URL? = nil
    ) async throws -> SessionHistoryReadResult {
        guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
            return SessionHistoryReadResult(
                messages: [],
                stats: SessionHistoryReadStats(mode: "invalid_session_id")
            )
        }
        let path = try transcriptPath(for: safeId, transcriptURL: transcriptURL)
        let read = try await StandingTranscripts.now(safeId, at: path, keeping: false)
        return read.value?.evidence(bytesRead: read.brought?.bytes ?? 0)
            ?? SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(mode: "missing"))
    }

    @concurrent nonisolated func standing(_ id: String) async throws -> StandingTranscripts.Reading {
        guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
            throw SessionTranscriptError(
                errorDescription: "Conversation history has an invalid session id. Select a valid conversation before continuing.")
        }
        return try await StandingTranscripts.now(safeId, at: DataRootPaths.liveTranscript(safeId, in: dataRoot), laying: true)
    }

    package nonisolated func transcriptPath(for safeId: String, transcriptURL: URL?) throws -> URL {
        let path = transcriptURL ?? DataRootPaths.liveTranscript(safeId, in: dataRoot)
        let parent = path.resolvingSymlinksInPath().deletingLastPathComponent()
        guard ["chat/messages", "chat/archive/messages"].contains(where: {
            parent.path == dataRoot.appendingPathComponent($0).resolvingSymlinksInPath().path
        }) else {
            throw NSError(domain: "NativeAgent.ChatHistory", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "That conversation's file is outside the folders conversations live in. Its data was left unchanged."])
        }
        return path
    }

    nonisolated func savedLines(forSessionId id: String) async throws -> [StandingTranscript.Line] {
        guard let safeId = NativeAgentChatSessionID.normalizedPathComponent(id) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        guard let lines = try await StandingTranscripts.now(safeId, at: transcriptPath(for: safeId, transcriptURL: nil)).value?.lines else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return lines
    }

    package struct DecodedRow: Sendable {
        package let value: JSONValue?
        package let message: HistoryChatMessage?

        init(_ value: JSONValue?) {
            self.value = value
            message = value?.objectValue.flatMap { fields in
                let row = SavedRow(fields, in: nil, from: .held(value))
                return row.isMessage ? HistoryChatMessage(row) : nil
            }
        }
    }

    package nonisolated static func decodeRow(_ line: String) -> DecodedRow {
        let words = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return DecodedRow(autoreleasepool { (try? ContactThread.decodeRow(Data(words.utf8))).map(JSONValue.object) })
    }
}
