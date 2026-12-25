import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `SignedPeerEvidenceStore.swift` | The newest signed contact from the phone, one kept value |

public enum SignedPeerEvidenceStore {
    public static func path(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("mobile", isDirectory: true)
            .appendingPathComponent("signed_peer_evidence.json")
    }

    public static func load(dataRoot: URL) throws -> SignedPeerEvidence? { try saved(dataRoot).read() }

    private static func saved(_ dataRoot: URL) -> Kept<SignedPeerEvidence?> {
        .at(path(dataRoot: dataRoot), empty: nil, form: .json([.sortedKeys], iso8601: true))
    }

    @concurrent public static func record(
        eventID: String,
        channel: SignedPeerEvidence.Channel,
        peerCreatedAt: Date,
        observedAt: Date = Date(),
        dataRoot: URL
    ) async throws -> SignedPeerEvidence {
        let cleanID = eventID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, cleanID.utf8.count <= 128 else {
            throw PersistenceCoreError.ioFailure("Signed phone evidence needs its authenticated event ID (1–128 UTF-8 bytes).")
        }
        let candidate = SignedPeerEvidence(
            eventID: cleanID,
            channel: channel,
            peerCreatedAt: peerCreatedAt,
            observedAt: observedAt
        )
        return try saved(dataRoot).edit(.startOver) { evidence in
            if let evidence, evidence.contactAt > candidate.contactAt { return evidence }
            evidence = candidate
            return candidate
        }
    }
}
