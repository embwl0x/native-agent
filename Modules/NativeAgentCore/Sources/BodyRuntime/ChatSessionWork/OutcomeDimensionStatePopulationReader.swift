import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `OutcomeDimensionStatePopulationReader.swift` | Read bounded transcript and reaction-evidence populations |

/// Undecodable outcomes remain absent observations in the denominator.
/// Read the assistant population through SessionHistoryReader so framing and identity rules cannot drift.
public struct OutcomeDimensionStatePopulationReader: Sendable {
    private static let maximumCandidateFiles = 128
    private static let maximumTranscriptBytes = 1_024 * 1_024
    private static let maximumPopulationBytes = 16 * 1_024 * 1_024
    private static let maximumTranscriptRows = 10_000
    private let dataRoot: URL
    private let since: Date?

    public init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        since: Date? = nil
    ) {
        self.dataRoot = dataRoot
        self.since = since
    }

    private func candidateFiles(in directory: URL) throws -> (files: [(URL, Date)], count: Int) {
        var enumerationError: Error?
        guard let entries = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw PersistenceCoreError.ioFailure("chat messages population could not be enumerated")
        }
        var candidates: [(URL, Date)] = []
        var candidateCount = 0
        for case let url as URL in entries {
            guard url.pathExtension == "jsonl",
                  let values = try? url.resourceValues(
                    forKeys: [.isRegularFileKey, .contentModificationDateKey]
                  ),
                  values.isRegularFile == true else { continue }
            let modified = values.contentModificationDate ?? .distantPast
            if let since, modified < since { continue }
            candidateCount += 1
            candidates.append((url, modified))
            candidates.sort { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.lastPathComponent < rhs.0.lastPathComponent
            }
            if candidates.count > Self.maximumCandidateFiles { candidates.removeLast() }
        }
        if let enumerationError { throw enumerationError }
        return (candidates, candidateCount)
    }

    public func read() async throws -> OutcomeDimensionStateAudit {
        let directory = DataRootPaths.chatDirectory(in: dataRoot)
            .appendingPathComponent("messages", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) else {
            return .make([], sourceStatus: "absent")
        }
        guard isDirectory.boolValue else {
            throw PersistenceCoreError.ioFailure(
                "chat messages population path is not a directory: \(directory.path)"
            )
        }
        let (candidates, candidateCount) = try candidateFiles(in: directory)

        let history = SessionHistoryReader(dataRoot: dataRoot)
        let reactionKeys = try await OutcomeFeedbackStore(dataRoot: dataRoot)
            .reactionEvidenceKeys()
        var population = OutcomeDimensionStateAudit.Population()
        var bytesRead = 0
        var filesRead = 0
        var truncated = candidateCount > candidates.count
        for (url, _) in candidates {
            guard bytesRead < Self.maximumPopulationBytes else {
                truncated = true
                break
            }
            let sessionID = url.deletingPathExtension().lastPathComponent
            let result = try await history.messagesWithStats(
                forSessionId: sessionID,
                limit: Self.maximumTranscriptRows,
                maximumBytes: min(Self.maximumTranscriptBytes, Self.maximumPopulationBytes - bytesRead)
            )
            filesRead += 1
            bytesRead += Int(result.stats.bytesRead)
            let sourceSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            truncated = truncated || result.stats.truncated
                || result.stats.malformedRowCount > 0 || result.stats.invalidShapeRowCount > 0
                || ["missing", "read_failed", "invalid_encoding"].contains(result.stats.mode)
                || (result.stats.bytesRead == 0 && sourceSize != 0)
            let messages = result.messages
            for (index, message) in messages.enumerated() where message.role == "assistant" {
                if let since {
                    let timestamp = NativeTimestampFormat.parseISO8601FractionalFirst(message.timestamp)
                    guard let timestamp, timestamp >= since else { continue }
                }
                guard case .object(let row)? = message.extras,
                      case .object(let metadata)? = row["metadata"],
                      let raw = metadata["outcomeObservation"] else {
                    population.add(nil)
                    continue
                }
                let observation = ResponseOutcomeObservationV2(jsonValue: raw)
                // Historical adjacency proves continuation, never sentiment; reads manufacture no feedback records.
                if let observation,
                   reactionKeys.contains(OutcomeReactionEvidenceKey(
                    sessionID: observation.sessionID,
                    messageID: observation.messageID,
                    turnID: observation.turnID
                   )) || (messages.indices.contains(index + 1)
                    && messages[index + 1].role == "user"
                    && OutcomeFeedbackStore.hasCanonicalContinuation(
                        assistant: row, reaction: messages[index + 1].extras ?? .null,
                        precedingRows: messages[..<index].reversed().lazy.map { $0.extras ?? .null },
                        sessionID: observation.sessionID)) {
                    population.add(observation.promotingReactionEvidence())
                } else {
                    population.add(observation)
                }
            }
        }
        return population.audit(
            sourceStatus: truncated ? "truncated" : "measured",
            populationNote: truncated
                ? """
                    Outcome population is incomplete: read \(filesRead) of \(candidateCount) candidate transcripts within file, row and byte limits; \
                    unreadable or malformed rows are excluded.
                    """
                : nil
        )
    }
}
