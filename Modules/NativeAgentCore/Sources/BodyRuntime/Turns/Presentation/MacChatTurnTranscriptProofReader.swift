import Foundation
import Darwin
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
@_exported import MindCore
// Blueprint: | `MacChatTurnTranscriptProofReader.swift` | Read bounded exact terminal proof from a transcript |

public enum MacChatTurnTranscriptTerminalProof: Sendable, Equatable {
    case completed
    case incomplete
    case waitingOnPerson
    case failed
    case canceled
    case absent
    case unavailable
}

public enum MacChatTurnTranscriptProofReaderError: Error, Sendable, Equatable {
    case invalidEvidence
}

public actor MacChatTurnTranscriptProofReader {
    public static let maximumBytes = 2 * 1_024 * 1_024
    public static let maximumLines = 512

    private let dataRoot: URL

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    public func proof(
        for identity: MacChatTurnIdentity
    ) async throws -> MacChatTurnTranscriptTerminalProof {
        let path = try Self.path(for: identity, dataRoot: dataRoot)
        let proof = try await DurableFiles.withFileLock(path) {
            try Self.readLocked(path: path, identity: identity)
        }
        guard proof == .absent else { return proof }
        guard let heard = try await ExperienceStore.at(dataRoot).experience(identity.turnId),
              let run = heard.evidence.first(where: { $0.source == "run" }) else { return .absent }
        return try TurnRunner.silentTurn(dataRoot: dataRoot, sessionId: identity.sessionId,
            runId: run.id, turnId: identity.turnId) == nil ? .absent : .completed
    }

    private nonisolated static func path(for identity: MacChatTurnIdentity, dataRoot: URL) throws -> URL {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(
            identity.sessionId
        ) else {
            throw MacChatTurnTranscriptProofReaderError.invalidEvidence
        }
        return dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent("\(safeSessionId).jsonl")
    }

    private nonisolated static func readLocked(
        path: URL,
        identity: MacChatTurnIdentity
    ) throws -> MacChatTurnTranscriptTerminalProof {
        var info = stat()
        let result = path.path.withCString { unsafe lstat($0, &info) }
        if result != 0 {
            guard errno == ENOENT else {
                throw MacChatTurnTranscriptProofReaderError.invalidEvidence
            }
            return .absent
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw MacChatTurnTranscriptProofReaderError.invalidEvidence
        }
        let values = try path.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
        ])
        guard values.isRegularFile == true,
              values.isSymbolicLink != true,
              let fileSize = values.fileSize,
              fileSize >= 0 else {
            throw MacChatTurnTranscriptProofReaderError.invalidEvidence
        }
        guard fileSize > 0 else { return .absent }

        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.close() }
        let byteCount = min(fileSize, maximumBytes)
        let start = fileSize - byteCount
        try handle.seek(toOffset: UInt64(start))
        var data = try handle.read(upToCount: byteCount) ?? Data()
        if start > 0 {
            guard let newline = data.firstIndex(of: 0x0A) else {
                throw MacChatTurnTranscriptProofReaderError.invalidEvidence
            }
            data.removeSubrange(data.startIndex...newline)
        }
        guard data.isEmpty || data.last == 0x0A,
              let text = String(data: data, encoding: .utf8) else {
            throw MacChatTurnTranscriptProofReaderError.invalidEvidence
        }
        var lines = text.components(separatedBy: "\n")
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw MacChatTurnTranscriptProofReaderError.invalidEvidence
        }
        if lines.count > maximumLines {
            lines = Array(lines.suffix(maximumLines))
        }

        var rows: [[String: JSONValue]] = []
        rows.reserveCapacity(lines.count)
        for line in lines {
            guard let data = line.data(using: .utf8),
                  case .object(let row) = try JSONValue.parse(data) else {
                throw MacChatTurnTranscriptProofReaderError.invalidEvidence
            }
            rows.append(row)
        }
        return try classify(rows: rows, identity: identity)
    }

    private nonisolated static func classify(
        rows: [[String: JSONValue]],
        identity: MacChatTurnIdentity
    ) throws -> MacChatTurnTranscriptTerminalProof {
        for row in rows.reversed() {
            guard case .string("assistant")? = row["role"],
                  case .object(let metadata)? = row["metadata"],
                  metadata["turnTraceId"] == .string(identity.turnId) else {
                continue
            }
            return try terminalReply(row, metadata: metadata, sessionId: identity.sessionId).proof
        }
        return .absent
    }

    nonisolated static func terminalState(in metadata: [String: JSONValue]) throws -> TurnEngineResult.TerminalState? {
        guard metadata["completionState"] != nil || metadata["terminalState"] != nil else { return nil }
        guard case .string(let completion)? = metadata["completionState"], completion == "completed" || completion == "incomplete",
              case .string(let rawState)? = metadata["terminalState"], let state = TurnEngineResult.TerminalState(rawValue: rawState),
              state != .completed || completion == "completed" else {
            throw MacChatTurnTranscriptProofReaderError.invalidEvidence
        }
        return state
    }

    nonisolated static func terminalReply(
        _ row: [String: JSONValue], metadata: [String: JSONValue], sessionId: String
    ) throws -> (proof: MacChatTurnTranscriptTerminalProof, content: String?, completionMarked: Bool) {
        guard row["sessionId"] == .string(sessionId),
              case .string(let source)? = row["source"],
              let observation = metadata["outcomeObservation"],
              let receipt = ResponseOutcomeObservationV2(jsonValue: observation),
              metadata["turnTraceId"] == .string(receipt.turnID),
              row["id"] == .string(receipt.messageID),
              receipt.sessionID == sessionId,
              receipt.surface == source || receipt.surface == ChatThreadKind.surface(transcriptSource: source) else {
            throw MacChatTurnTranscriptProofReaderError.invalidEvidence
        }
        let partial = try strictBoolean(metadata["partial"])
        let canceled = try strictBoolean(metadata["cancelled"])
        let completion = metadata["completionState"]
        let proof: MacChatTurnTranscriptTerminalProof
        switch receipt.responsePersistence {
        case "persisted" where !partial && !canceled:
            switch try terminalState(in: metadata) {
            case .completed: proof = .completed
            case .waiting: proof = .waitingOnPerson
            case .failed, .interrupted, .stopped: proof = .incomplete
            case nil: proof = .absent
            }
        case "failed" where !partial && !canceled, "partial" where partial && !canceled:
            proof = .failed
        case "cancelled" where partial && canceled:
            proof = .canceled
        default:
            proof = .absent
        }
        return (proof, row["content"]?.stringValue, completion == .string("completed"))
    }

    private nonisolated static func strictBoolean(_ value: JSONValue?) throws -> Bool {
        switch value {
        case nil:
            return false
        case .bool(let value):
            return value
        default:
            throw MacChatTurnTranscriptProofReaderError.invalidEvidence
        }
    }
}
