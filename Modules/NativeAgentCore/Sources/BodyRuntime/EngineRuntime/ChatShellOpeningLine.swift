import Foundation
import Observation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `ChatShellOpeningLine.swift` | Read and cache revision-keyed opening speech and last turns |

/// Warm transcript generations before index publication; unresolved rows must remain distinct from empty transcripts.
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

    /// Scan by rows so context blocks cannot hide user speech; cap bytes to bound runaway files.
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
            let projections = try await ChatTranscriptCache.shared.shellProjections(for: sessions, dataRoot: dataRoot, cached: cache)
            try Task.checkCancellation()
            return projections
        }, publish: { projections in
            guard cache != projections else { return }
            cache = projections
            revision &+= 1
        })
    }

    nonisolated static func revision(for session: NativeAgentShared.ChatSession) -> String {
        "\(session.transcriptGeneration ?? -1)#\(session.messageCount ?? -1)"
    }

    nonisolated static func read(sessionID: String, dataRoot: URL) throws -> OpeningLine {
        guard let safeID = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let url = DataRootPaths.chatDirectory(in: dataRoot)
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent("\(safeID).jsonl")
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) }
        catch let error as CocoaError where error.isFileAbsent { return OpeningLine(issue: "The conversation transcript is missing.") }
        defer { try? handle.close() }

        var firstBridge: String? = nil
        var projection = OpeningLine()
        var buffer = Data()
        var read = 0
        var rows = 0
        let newline = UInt8(ascii: "\n")

        while rows < rowBudget, read < byteCeiling {
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            read += chunk.count
            buffer.append(chunk)
            guard let lastBreak = buffer.lastIndex(of: newline) else { continue }
            let whole = buffer[..<lastBreak]
            buffer = Data(buffer[buffer.index(after: lastBreak)...])
            for line in whole.split(separator: newline) {
                rows += 1
                if rows > rowBudget { break }
                guard let object = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                guard let spoken = spokenLine(object) else { continue }
                if !ChatShellConversationRow.hasBridgePrefix(spoken) {
                    projection.line = spoken
                    return projection
                } else if firstBridge == nil {
                    firstBridge = ChatShellConversationRow.stripBridgePrefix(spoken)
                }
            }
        }
        projection.line = firstBridge
        if rows >= rowBudget || read >= byteCeiling {
            projection.issue = "The opening speech could not be determined within 200 rows or 1 MiB."
        }
        return projection
    }

    nonisolated private static func spokenLine(_ object: [String: Any]) -> String? {
        guard let content = object["content"] as? String
        else { return nil }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let role = (object["role"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard role == "user" else { return nil }
        // Bracketed pipeline notes contain no user words to name a conversation.
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), !trimmed.contains("\n") {
            return nil
        }
        return trimmed
    }
    nonisolated static func readLastTurn(sessionID: String, dataRoot: URL) throws -> String? {
        guard let safeID = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else { throw CocoaError(.fileReadInvalidFileName) }
        let url = DataRootPaths.chatDirectory(in: dataRoot)
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent("\(safeID).jsonl")
        guard let read = try SwiftNativePersistenceCore.tailPhysicalLines(url, limit: .max, maxBytes: tailBytes)
        else { return nil }
        // A completed newest row cannot be stepped over to certify older speech.
        for line in read.lines.dropFirst(read.leadingFragment ? 1 : 0).reversed() {
            if line.isEmpty { continue }
            guard let object = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if let stamp = object["createdAt"] as? String, !stamp.isEmpty {
                return stamp
            }
            throw CocoaError(.fileReadCorruptFile)
        }
        return nil
    }
}
