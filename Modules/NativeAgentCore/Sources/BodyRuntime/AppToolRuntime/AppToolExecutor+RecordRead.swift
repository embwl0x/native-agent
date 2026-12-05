import SenseCore
import MindCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+RecordRead.swift` | Checked experience and trace reads |

extension AppToolExecutor {
    @MainActor
    func runRecordRead(input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        return await Self.readRecord(input, root: root, turn: turn)
    }

    /// Store lookup, reads and JSON parsing run away from the UI actor; the store alone owns the SQL and event fold.
    @concurrent private static func readRecord(_ input: [String: JSONValue], root: URL, turn: Turn) async -> JSONValue {
        guard case .string(let grain)? = input["of"], ["experiences", "details"].contains(grain) else {
            return failure("invalid_args", "record.read requires of:experiences or of:details.")
        }
        let filters: Set<String> = grain == "experiences" ? ["id", "id_prefix", "kind", "open_only"]
            : ["subject", "subject_prefix", "kind", "source", "since"]
        let accepted = filters.union(["of", "limit"])
        let misplaced = input.keys.filter { !$0.hasPrefix("__") && !accepted.contains($0) }.sorted()
        guard misplaced.isEmpty else {
            return failure("invalid_args", "These filters do not apply to \(grain): \(misplaced.joined(separator: ", ")).")
        }
        for key in filters.subtracting(["open_only"]) where input[key] != nil {
            guard case .string? = input[key] else { return failure("invalid_args", "\(key) must be a string; omit it to leave it unfiltered.") }
        }
        let limit: Int
        switch input["limit"] {
        case nil: limit = 20
        case .int(let value)? where value > 0:
            guard let count = Int(exactly: value) else { return failure("invalid_args", "limit is too large for this Mac.") }
            limit = count
        default: return failure("invalid_args", "limit must be a positive integer; omit it for 20.")
        }
        do {
            try Task.checkCancellation()
            let store = ExperienceStore.at(root)
            if grain == "experiences" {
                let kind: Experience.Kind?
                if let text = input["kind"]?.stringValue {
                    guard let value = Experience.Kind(rawValue: text) else {
                        return failure("invalid_args", "Experience kind must be heard, answer, act, decision, run, message, happening or thought.")
                    }
                    kind = value
                } else { kind = nil }
                let openOnly: Bool
                switch input["open_only"] {
                case nil: openOnly = false
                case .bool(let value)?: openOnly = value
                default: return failure("invalid_args", "open_only must be a boolean; omit it to read open and closed experiences.")
                }
                let id = input["id"]?.stringValue, idPrefix = input["id_prefix"]?.stringValue
                func readExperiences(ownSessionOnly: Bool) async throws -> (total: Int, items: [Experience], unreadable: [ExperienceStore.Unreadable])? {
                    let conversation: String?
                    if ownSessionOnly {
                        guard let session = ChatToolSessionInjection.currentSession(turn: turn) else { return nil }
                        conversation = session
                    } else {
                        conversation = nil
                    }
                    return try await store.recordedExperiences(id: id, idPrefix: idPrefix, kind: kind, openOnly: openOnly,
                        conversation: conversation, limit: limit)
                }
                var ownSessionOnly = turn.untrustedSteering
                var page = try await readExperiences(ownSessionOnly: ownSessionOnly)
                try Task.checkCancellation()
                if !ownSessionOnly, turn.untrustedSteering {
                    ownSessionOnly = true
                    page = try await readExperiences(ownSessionOnly: true)
                    try Task.checkCancellation()
                }
                guard let page else {
                    return .object(["status": .string("ok"), "of": .string(grain),
                        "matched_total": .int(0), "returned": .int(0),
                        "has_more": .bool(false), "items": .array([]), "unreadable": .array([]),
                        "effects": .string("none")])
                }
                let currentSession = ownSessionOnly ? ChatToolSessionInjection.currentSession(turn: turn) : nil
                let items = try page.items.compactMap { experience -> JSONValue? in
                    guard !ownSessionOnly || currentSession.map({ session in
                        experience.addressedTo.contains("conversation:" + session) || experience.owes.values.contains { $0.to == "conversation:" + session }
                            || experience.evidence.contains(.init(source: "conversation", id: session))
                    }) == true else { return nil }
                    guard case .object(var fields) = try JSONValue.fromEncodable(experience) else { throw CocoaError(.coderInvalidValue) }
                    fields["open"] = .bool(experience.isOpen)
                    fields["face"] = try JSONValue.fromEncodable(experience.face)
                    fields["outcome"] = try JSONValue.fromEncodable(experience.outcome)
                    fields["happening"] = try JSONValue.fromEncodable(experience.happening)
                    fields.merge(AppRelaunch.receiptFields(experience, store: store)) { _, value in value }
                    return .object(fields)
                }
                let unreadable: [JSONValue] = page.unreadable.map { record in
                    if ownSessionOnly { return .object(["error": .string("The unreadable experience's conversation could not be verified.")]) }
                    return .object(["id": .string(record.id), "event": .int(record.seq), "error": .string(record.words)])
                }
                return .object(["status": .string(unreadable.isEmpty ? "ok" : "partial"), "of": .string(grain),
                    "matched_total": .int(Int64(page.total)), "returned": .int(Int64(items.count)),
                    "has_more": .bool(page.total > items.count + unreadable.count), "items": .array(items), "unreadable": .array(unreadable),
                    "effects": .string("none")])
            }
            let since: Date?
            if let text = input["since"]?.stringValue {
                guard let date = NativeTimestampFormat.parseISO8601FractionalFirst(text) else {
                    return failure("invalid_args", "since must be an ISO 8601 timestamp with a timezone.")
                }
                since = date
            } else { since = nil }
            let source = input["source"]?.stringValue, subject = input["subject"]?.stringValue, kind = input["kind"]?.stringValue
            let subjectPrefix = input["subject_prefix"]?.stringValue
            func readDetails(ownSessionOnly: Bool) async throws -> (total: Int, items: [ExperienceStore.Detail])? {
                var query = ExperienceStore.DetailQuery(sources: source.map { [$0] },
                    subjects: subject.map { [$0] }, kinds: kind.map { [$0] }, from: since,
                    limit: limit, newestFirst: true, subjectPrefix: subjectPrefix)
                if ownSessionOnly {
                    guard let session = ChatToolSessionInjection.currentSession(turn: turn) else { return nil }
                    query.conversation = session
                }
                return try await store.recordedDetails(query)
            }
            var ownSessionOnly = turn.untrustedSteering
            var page = try await readDetails(ownSessionOnly: ownSessionOnly)
            try Task.checkCancellation()
            if !ownSessionOnly, turn.untrustedSteering {
                ownSessionOnly = true
                page = try await readDetails(ownSessionOnly: true)
                try Task.checkCancellation()
            }
            guard let page else {
                return .object(["status": .string("ok"), "of": .string(grain),
                    "matched_total": .int(0), "returned": .int(0), "selected": .int(0),
                    "has_more": .bool(false), "items": .array([]), "gaps": .array([]), "effects": .string("none")])
            }
            let currentSession = ownSessionOnly ? ChatToolSessionInjection.currentSession(turn: turn) : nil
            var items: [JSONValue] = [], gaps: [JSONValue] = []
            for detail in page.items {
                var fields: [String: JSONValue] = ["seq": .int(detail.seq), "at": .string(NativeTimestampFormat.fractionalZulu(detail.at)),
                    "source": .string(detail.source), "kind": .string(detail.kind), "subject": .string(detail.subject),
                    "once": try JSONValue.fromEncodable(detail.once)]
                do {
                    guard detail.row.count <= ExperienceStore.maxRowBytes else {
                        throw ExperienceStore.DetailError.tooLarge(detail.kind, detail.row.count)
                    }
                    let row = try JSONValue.parse(detail.row)
                    let session = detail.source == "trust" && detail.kind == "consent"
                        ? row.objectValue?["origin"]?.objectValue?["session_id"] : row.objectValue?["sessionId"]
                    guard !ownSessionOnly || currentSession.map({
                        session == .string($0)
                    }) == true else { continue }
                    fields["row"] = row
                    items.append(.object(fields))
                } catch {
                    if ownSessionOnly {
                        gaps.append(.object(["error": .string("The unreadable detail's conversation could not be verified.")]))
                        continue
                    }
                    fields["error"] = .string(error.localizedDescription)
                    fields["remedy"] = Repair.remedy(owner: "experiences/experiences.sqlite",
                        nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("doctor.run")])]), tap: nil)
                    gaps.append(.object(fields))
                }
            }
            return .object(["status": .string(gaps.isEmpty ? "ok" : "partial"), "of": .string(grain),
                "matched_total": .int(Int64(page.total)), "returned": .int(Int64(items.count)), "selected": .int(Int64(page.items.count)),
                "has_more": .bool(page.total > page.items.count), "items": .array(items), "gaps": .array(gaps), "effects": .string("none")])
        } catch {
            return ownedFailure(error, code: "record_unreadable", owner: "experiences/experiences.sqlite",
                instruction: "Inspect the experience store's cause with Doctor; an unreadable record does not establish missing history.",
                next: ["action": .string("doctor.run")], effects: .none)
        }
    }
}
