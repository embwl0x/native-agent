import Foundation
import Observation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `ChatShellOpeningLine.swift` | Read and cache revision-keyed opening speech and last turns |

@MainActor
@Observable
public final class ChatShellOpeningLine {
    private static var owners: [URL: ChatShellOpeningLine] = [:]

    public static func forRoot(_ dataRoot: URL) -> ChatShellOpeningLine {
        let root = dataRoot.standardizedFileURL
        if let owner = owners[root] { return owner }
        let owner = ChatShellOpeningLine(dataRoot: root)
        owners[root] = owner
        return owner
    }

    nonisolated private static let rowBudget = 200
    nonisolated private static let byteCeiling = 1 << 20
    nonisolated private static let chunkSize = 64 * 1024
    nonisolated private static let tailBytes = 8_192
    struct OpeningLine: Sendable, Equatable {
        var revision = ""
        var line: String? = nil
        var lastTurn: String? = nil
        var issue: String? = nil
    }
    @ObservationIgnored private var cache: [String: OpeningLine] = [:]
    var reading: [String: OpeningLine] { _ = revision; return cache }
    @ObservationIgnored private let warmRead = LatestRead()
    public private(set) var revision: UInt64 = 0

    private let dataRoot: URL
    private init(dataRoot: URL) { self.dataRoot = dataRoot }

    func prepareProjections(_ sessions: [NativeAgentShared.ChatSession]) async throws -> [String: OpeningLine] {
        try await warmRead.read({
            let projections = try await Self.projections(for: sessions, dataRoot: dataRoot, cached: cache)
            try Task.checkCancellation()
            return projections
        }, publish: { projections in
            guard cache != projections else { return }
            cache = projections
            revision &+= 1
        })
    }

    @concurrent nonisolated private static func projections(
        for sessions: [NativeAgentShared.ChatSession], dataRoot: URL,
        cached: [String: OpeningLine]
    ) async throws -> [String: OpeningLine] {
        var projections: [String: OpeningLine] = [:]
        for session in sessions {
            try Task.checkCancellation()
            let revision = Self.revision(for: session)
            if let hit = cached[session.id], hit.revision == revision, hit.issue == nil {
                projections[session.id] = hit
            } else {
                do {
                    var projection = session.workOpening == nil ? try read(
                        sessionID: session.id, expectsMessages: (session.messageCount ?? 0) > 0, dataRoot: dataRoot) : OpeningLine()
                    if session.messageCount == 0 { projection.issue = nil }
                    projection.revision = revision
                    projection.lastTurn = try readLastTurn(sessionID: session.id, dataRoot: dataRoot)
                    projections[session.id] = projection
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    projections[session.id] = .init(revision: revision,
                        issue: UserFacingError.cause(error, action: "read this conversation's transcript"))
                }
            }
        }
        return projections
    }

    nonisolated static func revision(for session: NativeAgentShared.ChatSession) -> String {
        "\(session.transcriptGeneration ?? -1)#\(session.messageCount ?? -1)"
    }

    nonisolated static func read(sessionID: String, expectsMessages: Bool, dataRoot: URL) throws -> OpeningLine {
        let url = try transcriptPath(sessionID: sessionID, dataRoot: dataRoot)
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) }
        catch let error as CocoaError where error.isFileAbsent { return OpeningLine(issue: "The conversation transcript is missing.") }
        defer { try? handle.close() }

        var firstBridge: String? = nil
        var projection = OpeningLine()
        var buffer = Data()
        var read = 0
        var rows = 0
        var hasMessage = false
        let newline = UInt8(ascii: "\n")

        while rows < rowBudget, read < byteCeiling {
            let chunk = try handle.read(upToCount: min(chunkSize, byteCeiling - read))
            let reachedEnd = chunk?.isEmpty != false
            var scan = buffer.endIndex
            if let chunk {
                read += chunk.count
                buffer.append(chunk)
            }
            var start = buffer.startIndex
            while start < buffer.endIndex, rows < rowBudget {
                let end = buffer[scan...].firstIndex(of: newline) ?? buffer.endIndex
                guard end < buffer.endIndex || reachedEnd else { break }
                let line = buffer[start..<end]
                start = end == buffer.endIndex ? end : buffer.index(after: end)
                scan = start
                guard !line.isEmpty else { continue }
                rows += 1
                guard let message = message(in: line) else { continue }
                hasMessage = true
                guard let spoken = spokenLine(message) else { continue }
                if !ChatShellConversationRow.hasBridgePrefix(spoken) {
                    projection.line = spoken
                    return projection
                } else if firstBridge == nil {
                    firstBridge = ChatShellConversationRow.stripBridgePrefix(spoken)
                }
            }
            if reachedEnd { break }
            if start != buffer.startIndex { buffer = Data(buffer[start...]) }
        }
        projection.line = firstBridge
        if rows >= rowBudget || read >= byteCeiling {
            projection.issue = "The opening speech could not be determined within 200 rows or 1 MiB."
        } else if expectsMessages, !hasMessage {
            projection.issue = "The conversation transcript has no readable messages although the index records messages."
        }
        return projection
    }

    nonisolated private static func spokenLine(_ message: HistoryChatMessage) -> String? {
        let role = message.role
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard role == "user", !message.row.line.isWorkCopy else { return nil }
        let trimmed = WordlessMessage.spoken(message.content, attached: message.row.hasAttachments).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), !trimmed.contains("\n") {
            return nil
        }
        return trimmed
    }

    nonisolated static func readLastTurn(sessionID: String, dataRoot: URL) throws -> String? {
        func isDated(_ line: StandingTranscript.Line) -> Bool { line.message?.timestamp.isEmpty == false }
        return try StandingTranscripts.end(sessionID, at: transcriptPath(sessionID: sessionID, dataRoot: dataRoot), newest: tailBytes,
                                           enough: { $0.lines.contains(where: isDated) }).value?.lines.last(where: isDated)?.message?.timestamp
    }

    nonisolated private static func transcriptPath(sessionID: String, dataRoot: URL) throws -> URL {
        guard let safeID = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return try SessionHistoryReader(dataRoot: dataRoot).transcriptPath(for: safeID, transcriptURL: nil)
    }

    nonisolated private static func message(in line: Data) -> HistoryChatMessage? {
        String(data: line, encoding: .utf8).flatMap { SessionHistoryReader.decodeRow($0).message }
    }
}
