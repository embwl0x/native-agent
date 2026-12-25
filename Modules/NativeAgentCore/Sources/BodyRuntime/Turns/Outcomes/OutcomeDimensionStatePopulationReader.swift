import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `OutcomeDimensionStatePopulationReader.swift` | Read a bounded population of the outcomes saved with replies |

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
        func keepNewest() {
            candidates.sort { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.lastPathComponent < rhs.0.lastPathComponent
            }
            if candidates.count > Self.maximumCandidateFiles {
                candidates.removeLast(candidates.count - Self.maximumCandidateFiles)
            }
        }
        for case let url as URL in entries where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  let regular = values.isRegularFile, let modified = values.contentModificationDate else {
                candidateCount += 1
                continue
            }
            guard regular, since.map({ modified >= $0 }) ?? true else { continue }
            candidateCount += 1
            candidates.append((url, modified))
            if candidates.count == 2 * Self.maximumCandidateFiles { keepNewest() }
        }
        keepNewest()
        if let enumerationError { throw enumerationError }
        return (candidates, candidateCount)
    }

    public func read() throws -> OutcomeDimensionStateAudit {
        let directory = DataRootPaths.chatDirectory(in: dataRoot)
            .appendingPathComponent("messages", isDirectory: true)
        let isDirectory: Bool?
        do { isDirectory = try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory }
        catch CocoaError.fileReadNoSuchFile { return .make([], sourceStatus: "absent") }
        guard isDirectory == true else {
            throw PersistenceCoreError.ioFailure(
                "chat messages population path is not a directory: \(directory.path)"
            )
        }
        let (candidates, candidateCount) = try candidateFiles(in: directory)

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
            let room = min(Self.maximumTranscriptBytes, Self.maximumPopulationBytes - bytesRead)
            guard let read = try? StandingTranscripts.end(sessionID, at: url, newest: room).value else {
                try Task.checkCancellation()
                truncated = true
                bytesRead += room
                continue
            }
            let lines = read.newest(room), messages = lines.compactMap(\.message)
            filesRead += 1
            bytesRead += min(room, read.bytes)
            truncated = truncated || lines.count < read.lines.count || !read.isWhole
                || lines.contains(where: \.isUnread) || messages.count > Self.maximumTranscriptRows
            for message in messages.suffix(Self.maximumTranscriptRows) where message.role == "assistant" {
                if let since {
                    guard let timestamp = message.recordedDate else { truncated = true; continue }
                    guard timestamp >= since else { continue }
                }
                guard case .object(let row)? = try? message.passing() else {
                    truncated = true
                    continue
                }
                population.add(ResponseOutcomeObservationV2.read(from: row, sessionID: sessionID))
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
