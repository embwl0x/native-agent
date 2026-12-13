import MindCore
import struct MindCore.MemoryRecord
import enum NativeAgentShared.NativeTimestampFormat
import Foundation
import NativeAgentCore
import enum NativeAgentShared.ChatThreadKind
import PersistenceCore
import SenseCore

// Blueprint: | `REMLessonOrigin.swift` | `REMLessonOrigin`; Idempotent origins preserve source disclosure. |

public enum REMLessonOrigin {
    public static let kind = "lesson_origin"
    static let momentLimit = 3
    static let quoteCap = 160

    static func sourceDays(_ row: REMProposalRow) -> Set<String> {
        var out = Set<String>()
        for ref in (row.supportingPassages ?? []).flatMap(\.sourceRefs) {
            guard let at = ref.lastIndex(of: "@"), let colon = ref.firstIndex(of: ":"), colon < at else { continue }
            let body = ref[ref.index(after: colon)..<at]
            guard let slash = body.lastIndex(of: "/") else { continue }
            out.insert("\(body[..<slash])|\(ref[ref.index(after: at)...])")
        }
        return out
    }

    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 4 })
    }

    public static func originMoments(
        for row: REMProposalRow,
        moments: [MemoryRecord],
        peerSessionTrusted: (String) throws -> Bool,
        dataRoot: URL = defaultDataRoot()
    ) throws -> [MemoryRecord] {
        let days = sourceDays(row)
        guard !days.isEmpty else { return [] }
        let about = words(((row.supportingPassages ?? []).map(\.quote) + [row.whatChanged ?? "", row.proposalText])
            .joined(separator: " "))
        let ranked: [(MemoryRecord, Int)] = try moments.compactMap { record in
            guard (record.status ?? "active") == "active", MemoryMoments.isMoment(record.extras),
                  let session = record.extras?.objectValue?["session_id"]?.stringValue,
                  let at = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(record.observedAt ?? record.createdAt),
                  days.contains("\(session)|\(MemoryDataProvenance.dayKey(at))"),
                  try ownExchange(record, session: session, peerSessionTrusted: peerSessionTrusted, dataRoot: dataRoot) else { return nil }
            let shared = words(record.text).intersection(about).count
            return shared > 0 ? (record, shared) : nil
        }
        return ranked.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.id < $1.0.id }
            .prefix(momentLimit).map(\.0)
    }

    static func ownExchange(_ record: MemoryRecord, session: String, peerSessionTrusted: (String) throws -> Bool, dataRoot: URL) throws -> Bool {
        guard let kind = try SessionConversation.checkedKind(session, dataRoot: dataRoot, includingArchived: true), kind != .unclassified else { return false }
        let author = record.extras?.objectValue?["author"]?.stringValue ?? "user"
        let peer = author != "user" || kind.isPeerConversation
        return try !peer || peerSessionTrusted(session)
    }

    public static func memoryID(for proposalID: String) -> String { "lesson-origin:" + proposalID }

    public static func originText(for row: REMProposalRow, moment: MemoryRecord?) -> String? {
        guard let changed = row.whatChanged?.trimmingCharacters(in: .whitespacesAndNewlines),
              !changed.isEmpty else { return nil }
        let lived = moment.flatMap { NativeTimestampFormat.parseOptionalISO8601FractionalFirst($0.observedAt ?? $0.createdAt) }.map { MemoryDataProvenance.dayKey($0) }
            ?? row.livedDates?.last
        let livedClause = lived.map { " (lived \($0))" } ?? ""
        guard let said = moment.flatMap({ $0.extras?.objectValue?["quote"]?.stringValue })?
            .trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty else {
            return "What changed: \(changed)\(livedClause)"
        }
        return "\"\(String(said.prefix(quoteCap)))\" — what changed: \(changed)\(livedClause)"
    }

    @discardableResult
    public static func record(
        _ row: REMProposalRow,
        memory: MemoryStore,
        dataRoot: URL
    ) async throws -> MemoryRecord? {
        let id = memoryID(for: row.id)
        if let kept = try await memory.authorityRecord(id: id) { return kept }
        let moments = try await memory.listMemory(kind: MemoryMoments.kind)
        var peerOwners: [(id: String, prefix: String)]?
        let behind = try originMoments(for: row, moments: moments, peerSessionTrusted: { session in
            if peerOwners == nil {
                let owners = ["claude", "codex", "omp"] + (try AgentPeerStore(dataRoot: dataRoot).list()).map(\.id)
                peerOwners = owners.map { ($0, ChatSessionRetention.contactSessionPrefix(owner: $0)) }
            }
            guard let owner = peerOwners?.first(where: { session.hasPrefix($0.prefix) }) else { return false }
            return PeerDataTaint.ownerTrusts(dataRoot, owner.id)
        }, dataRoot: dataRoot)
        guard let text = originText(for: row, moment: behind.first) else { return nil }
        var metadata: [String: JSONValue] = [
            "kind": .string(kind),
            "lesson": .string(row.proposalText),
            "proposal_id": .string(row.id),
            "what_changed": .string(row.whatChanged ?? ""),
            "moment_ids": .array(behind.map { .string($0.id) }),
            "lived_dates": .array((row.livedDates ?? []).prefix(8).map { .string($0) }),
        ]
        if let moment = behind.first, case .object(let source)? = moment.extras {
            for key in ["author", "session_id", "surface", "privacy", "permittedSurfaces", "surfaces"] {
                if let value = source[key] { metadata[key] = value }
            }
            let scoped = (moment.tags ?? []).filter { $0.hasPrefix("privacy:") || $0.hasPrefix("surface:") }
            if !scoped.isEmpty { metadata["tags"] = .array(scoped.map { .string($0) }) }
        }
        do {
            return try await memory.store(
                content: text, source: "rem-lesson-origin:\(row.id)", metadata: .object(metadata), id: id,
                context: MemoryWriteContext(turn: nil, senseReads: nil, telling: MemoryRoot.Telling(how: .inferred)))
        } catch {
            if let kept = try await memory.authorityRecord(id: id) { return kept }
            throw error
        }
    }
}
