import Foundation
import NativeAgentShared
// Blueprint: | `InlineInteractionWire.swift` | Encode and decode the inline-card transcript vocabulary |

public enum InlineInteractionWire {
    /// `metadata.kind` on the persisted `role: "tool"` row. PRESERVED after settlement, so "GitHub connected" stays a compact card in scrollback.
    public static let transcriptKind = "inline_interaction"
    public static let metadataKey = "interaction"
    public static let waitingStatus = "needs_input"
    public static let needsKey = "needs"
    public static let toolName = "request_interaction"

    /// Canonical JSON encoder/decoder for the transcript: ISO-8601 dates so a row is readable, diffable, and stable across surfaces.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    package static func checkedCard(in row: JSONValue, lifeID: String?) throws -> InlineInteraction? {
        guard let metadata = row.objectValue?["metadata"]?.objectValue,
              metadata["kind"] == .string(transcriptKind) else { return nil }
        guard let raw = metadata[metadataKey] else {
            throw PersistenceCoreError.ioFailure("The saved interaction card has no interaction payload. Repair its transcript row.")
        }
        var card = try decoder().decode(InlineInteraction.self, from: raw.serializedData(pretty: false))
        if let lifeID, let continuation = card.continuation,
           DataRootLife.life(of: continuation.lifeID) != lifeID,
           [.waiting, .claimed, .replaying, .stopped].contains(continuation.state) {
            card.continuation?.state = .stopped
            card.continuation?.reason = DataRootLife.stoppedReason
            card.state = .stopped(reason: DataRootLife.stoppedReason)
        }
        return card
    }
}
