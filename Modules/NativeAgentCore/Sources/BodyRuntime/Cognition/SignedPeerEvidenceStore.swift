import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `SignedPeerEvidenceStore.swift` | Read and write checked root-scoped signed peer evidence |

public enum SignedPeerEvidenceStore {
    public static func path(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("mobile", isDirectory: true)
            .appendingPathComponent("signed_peer_evidence.json")
    }

    public static func load(dataRoot: URL) throws -> SignedPeerEvidence? {
        let url = path(dataRoot: dataRoot)
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return nil }
        return try decode(data)
    }

    private static func decode(_ data: Data) throws -> SignedPeerEvidence {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SignedPeerEvidence.self, from: data)
    }

    public static func record(
        eventID: String,
        channel: SignedPeerEvidence.Channel,
        peerCreatedAt: Date,
        observedAt: Date = Date(),
        dataRoot: URL,
        publish: @Sendable (Result<SignedPeerEvidence, Error>) async -> Void
    ) async throws {
        let cleanID = eventID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, cleanID.utf8.count <= 128 else {
            throw PersistenceCoreError.ioFailure("Signed phone evidence needs its authenticated event ID (1–128 UTF-8 bytes).")
        }
        let url = path(dataRoot: dataRoot)
        let candidate = SignedPeerEvidence(
            eventID: cleanID,
            channel: channel,
            peerCreatedAt: peerCreatedAt,
            observedAt: observedAt
        )
        do {
            let result: Result<SignedPeerEvidence, Error>
            do {
                result = try await DurableFiles.withFileLock(url) {
                    let result = Result<SignedPeerEvidence, Error> {
                        if let current = try load(dataRoot: dataRoot), current.contactAt > candidate.contactAt {
                            return current
                        }
                        let encoder = JSONEncoder()
                        encoder.dateEncodingStrategy = .iso8601
                        encoder.outputFormatting = [.sortedKeys]
                        let data = try encoder.encode(candidate)
                        let committed = try decode(data)
                        try DurableFiles.writeDataAtomicDurable(data, to: url)
                        return committed
                    }
                    await publish(result)
                    return result
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                await publish(.failure(error))
                throw error
            }
            let committed = try result.get()
            RepairOwed.settle(dataRoot, operation: "mobile.signed_peer_evidence", evidence: .init(source: url.path, id: committed.eventID))
        } catch {
            if error is CancellationError { throw error }
            RepairOwed.owe(dataRoot, id: "signed-peer:" + cleanID, kind: .run,
                operation: "mobile.signed_peer_evidence", owner: url.path,
                words: "The authenticated phone contact could not be saved: " + error.localizedDescription,
                tap: "Repair mobile/signed_peer_evidence.json and its access, preserving existing evidence, then reconnect.")
            throw error
        }
    }
}
