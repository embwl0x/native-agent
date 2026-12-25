import Foundation
import Darwin
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
@_exported import MindCore
// Blueprint: | `MacChatTurnTranscriptProofReader.swift` | Read bounded exact terminal proof from a transcript; a turn with no reply that left the no-account card open waits on the person |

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
        let lines = try StandingTranscripts.lines(identity.sessionId, at: path, newest: maximumBytes).suffix(maximumLines)
        let rows = try lines.map { line in
            guard line.closed, let row = line.row else { throw MacChatTurnTranscriptProofReaderError.invalidEvidence }
            return row
        }
        for row in rows.reversed() where row.role == "assistant" && row.facts["turnTraceId"] == .string(identity.turnId) {
            let fields = try row.opened()
            guard case .object(let metadata)? = fields["metadata"] else { continue }
            return try terminalReply(fields, metadata: metadata, sessionId: identity.sessionId).proof
        }
        let asked = try rows.contains { row in
            guard row.row.interactionID != nil, case let fields = try row.opened(),
                  let card = fields["metadata"]?.objectValue?[InlineInteractionWire.metadataKey]?.objectValue,
                  card["continuation"]?.objectValue?["originTurnId"] == .string(identity.turnId),
                  let request = try InlineInteractionWire.checkedCard(in: .object(fields), lifeID: nil) else { return false }
            return request.kind == .modelChoice && request.asksForAccount && request.state.isOpen
        }
        return asked ? .waitingOnPerson : .absent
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
