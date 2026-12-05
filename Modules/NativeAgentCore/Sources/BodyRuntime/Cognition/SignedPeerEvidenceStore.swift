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
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SignedPeerEvidence.self, from: data)
    }

    public static func record(
        eventID: String,
        channel: SignedPeerEvidence.Channel,
        peerCreatedAt: Date,
        observedAt: Date = Date(),
        dataRoot: URL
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
            try await SwiftNativePersistenceCore.withFileLock(url) {
                if let current = try load(dataRoot: dataRoot), current.contactAt > candidate.contactAt {
                    return
                }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(candidate)
                try SwiftNativePersistenceCore.writeDataAtomicDurable(data, to: url)
            }
            RepairOwed.settle(dataRoot, operation: "mobile.signed_peer_evidence", evidence: .init(source: url.path, id: cleanID))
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
