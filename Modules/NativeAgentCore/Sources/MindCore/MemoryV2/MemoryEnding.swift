import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryEnding.swift` | A memory that is over: `valid_to` has passed, `ended` in its metadata says who said so, in which words and where, and what came in that ended it; its own words never change, it competes for no place, asked recall still finds it, and a restore takes the ending back. A plan that something broke says so the same way under `broke` and stands |

package struct MemoryEnding: Sendable, Equatable {
    static let key = "ended"
    static let brokeKey = "broke"
    package let at: Date
    package let by: String
    package let words: String
    let session: String?
    let message: String?
    package let record: String?
    package let who: String?
    package let open: String?
    package let source: Int?

    package init(at: Date, by: String, words: String, session: String? = nil, message: String? = nil,
                 record: String? = nil, who: String? = nil, open: String? = nil, source: Int? = nil) {
        (self.at, self.by, self.words, self.session, self.message) = (at, by, words, session, message)
        self.source = source
        (self.record, self.who, self.open) = (record, who, open)
    }

    var saved: JSONValue {
        var fields: [String: JSONValue] = ["by": .string(by), "words": .string(words), "at": .string(NativeTimestampFormat.fractionalZulu(at))]
        fields["session_id"] = session.map(JSONValue.string)
        fields["message_id"] = message.map(JSONValue.string)
        fields["record"] = record.map(JSONValue.string)
        fields["who"] = who.map(JSONValue.string)
        fields["source"] = source.map { .int(Int64($0)) }
        fields["open"] = open.map(JSONValue.string)
        return .object(fields)
    }

    private init?(_ value: JSONValue?) {
        guard let fields = value?.objectValue, let words = fields["words"]?.nonblankString, let record = fields["record"]?.nonblankString,
              let at = fields["at"]?.stringValue.flatMap(MemoryRecallScoring.parseTimestamp) else { return nil }
        self.init(at: at, by: fields["by"]?.stringValue ?? "", words: words, record: record, who: fields["who"]?.nonblankString,
                  open: fields["open"]?.nonblankString, source: fields["source"]?.exactIntegerValue)
    }

    package static func words(in metadata: JSONValue?) -> String? { metadata?.objectValue?[key]?.objectValue?["words"]?.nonblankString }
    package static func fromTheWorld(in metadata: JSONValue?) -> MemoryEnding? { MemoryEnding(metadata?.objectValue?[key]) }
    package static func broke(in metadata: JSONValue?) -> MemoryEnding? { MemoryEnding(metadata?.objectValue?[brokeKey]) }
}

extension MemoryRecord {
    package func hasEnded(at now: Date = Date()) -> Bool {
        status == "active" && MemoryLifecycle.isRecallEligible(lifecycle) && !MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: validTo, at: now)
    }
}

extension MemoryStore {
    @discardableResult
    package func endMemory(id: String, fingerprint: String, ending: MemoryEnding, context: MemoryWriteContext) async throws -> Bool {
        try await settleMemory(id: id, fingerprint: fingerprint, context: context) { start in
            let at = min(ending.at, Date())
            let from = start.flatMap(MemoryRecallScoring.parseTimestamp)
            return MemoryPatch(validTo: from.map { $0 > at } == true ? start : NativeTimestampFormat.fractionalZulu(at),
                               metadataMerge: [MemoryEnding.key: ending.saved])
        }
    }

    package func breakPlan(id: String, fingerprint: String, by ending: MemoryEnding, context: MemoryWriteContext) async throws -> Bool {
        if try await settleMemory(id: id, fingerprint: fingerprint, context: context, by: { _ in MemoryPatch(metadataMerge: [MemoryEnding.brokeKey: ending.saved]) }) {
            return true
        }
        guard let row = try await storage?.memory(id: id), row.isHeld() else { return false }
        return MemoryEnding.broke(in: row.metadata)?.record == ending.record
    }

    private func settleMemory(id: String, fingerprint: String, context: MemoryWriteContext, by patch: (String?) -> MemoryPatch) async throws -> Bool {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        guard let row = try await storage.memory(id: id), MemoryManagerLane.contentFingerprint(row.content) == fingerprint else { return false }
        let start = row.validFrom
        return try await storage.updateMemory(id: id, patch: patch(start), expectedContent: row.content, onlyIf: {
            $0.isHeld() && !MemoryStorage.metadataFlag($0.metadata, MemoryStorage.pendingAdmissionKey)
                && $0.validFrom == start && MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: $0.validTo, at: Date())
        }, context: context)?.changed == true
    }
}
