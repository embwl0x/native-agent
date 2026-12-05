import PersistenceCore
import MindCore
import Foundation
import NativeAgentCore
import SenseCore
import struct MindCore.MemoryRecord
// Blueprint: | `NativeCognitionRuntime+AssociationRejection.swift` | Reject exact memory associations after authority checks |

extension NativeCognitionRuntime {
    public func rejectAssociation(
        source: String,
        turn wantedTurn: String?,
        always: Bool,
        seat: StudioCanonTurnProvenance,
        callerTurn turn: Turn
    ) async -> (ok: Bool, detail: String) {
        await bootstrap()
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("memory:") {
            let record = try? await SwiftNativeMemoryV2.resolvedOwner(dataRoot: dataRoot)
                .authorityRecord(id: String(trimmed.dropFirst(7)))
            if let refusal = Self.rejectionRefusal(for: record) { return (false, refusal) }
        }
        var terms: [String] = []
        if !always {
            guard case .object(let record) = await why(turn: wantedTurn, callerTurn: turn),
                  let lane = [record["cue"], record["memory"]].compactMap({ $0 }).first,
                  case .object(let fields) = lane,
                  case .array(let signature)? = fields["signature"] else {
                return (false, "No why record for that turn to take its kind of thing from. Pass a turn from mind.why, or always: true.")
            }
            terms = signature.compactMap { if case .string(let term) = $0 { term } else { nil } }
            guard !terms.isEmpty else {
                return (false, "That turn had no content words to recognise it by. Pass always: true to stop it everywhere.")
            }
        }
        if let failure = await substrate.rejectAssociation(source: source, terms: terms, seat: seat) {
            return (false, failure)
        }
        publishRuntimeChange(reason: "mind:association_rejected")
        return (true, terms.isEmpty
            ? "\(source) will not surface again."
            : "\(source) will not surface for messages about \(terms.joined(separator: ", ")).")
    }

    /// Never suppress user-authorized pinned core, corrections or safety memory; unreadable authority fails closed.
    public static func rejectionRefusal(for record: MemoryRecord?) -> String? {
        guard let record else { return "that memory could not be read, so it cannot be checked; nothing was rejected" }
        let tags = Set((record.tags ?? []).map { $0.lowercased() })
        if record.pinned == true { return "that memory is pinned to your core; only the user unpins it" }
        if record.memoryKind == "correction" || tags.contains("correction") {
            return "that memory is a correction; corrections always stand"
        }
        if tags.contains("safety") { return "that memory is tagged safety; it always stands" }
        return nil
    }
}
