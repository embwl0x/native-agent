import SenseCore
import MindCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+RecordRead.swift` | Checked experience and trace reads in bounded pages that continue without naming an anonymous row |

extension AppToolExecutor {
    @MainActor
    func runRecordRead(input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        return await Self.readRecord(input, root: root, turn: turn)
    }

    private static let pageRows = 200
    private static let pageBytes = 256 << 10
    private static let wholeRowBytes = ProviderToolResultRecoveryStore.maxBodyUTF8Bytes - (64 << 10)

    private static func continued(_ input: [String: JSONValue], total: Int, skip: Int,
                                  rows: [(place: JSONValue, disclosed: Bool)]) -> (matched: Int, next: JSONValue?) {
        let matched = max(0, total - skip)
        guard matched > rows.count else { return (matched, nil) }
        var next = input.filter { !$0.key.hasPrefix("__") }
        let trailing: Int
        if let last = rows.lastIndex(where: { $0.disclosed }) {
            next["before"] = rows[last].place
            trailing = rows.count - 1 - last
        } else {
            trailing = skip + rows.count
        }
        next["skip"] = trailing > 0 ? JSONValue.int(Int64(trailing)) : nil
        return (matched, .object(next))
    }

    private static func clipped(_ row: Data) -> String {
        let text = String(decoding: row, as: UTF8.self).unicodeScalars
        var bytes = 0, end = text.startIndex
        for index in text.indices {
            bytes += ProviderToolResultRecoveryStore.jsonEscapedByteCount(text[index].value)
            guard bytes <= wholeRowBytes else { break }
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    @concurrent private static func readRecord(_ input: [String: JSONValue], root: URL, turn: Turn) async -> JSONValue {
        guard case .string(let grain)? = input["of"], ["experiences", "details"].contains(grain) else {
            return failure("invalid_args", "record.read requires of:experiences or of:details.")
        }
        let filters: Set<String> = grain == "experiences" ? ["id", "id_prefix", "kind", "open_only"]
            : ["subject", "subject_prefix", "kind", "source", "since"]
        let accepted = filters.union(["of", "limit", "before", "skip"])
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
        case .int(let value)? where value > 0: limit = Int(min(value, Int64(pageRows)))
        default: return failure("invalid_args", "limit must be a positive integer; omit it for 20.")
        }
        let skip: Int
        switch input["skip"] {
        case nil: skip = 0
        case .int(let value)? where value >= 0 && value <= Int64(Int32.max): skip = Int(value)
        default: return failure("invalid_args", "skip must be the non-negative count a page's next gives; omit it to start at before.")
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
                let before: (at: String, rowid: Int64)?
                if let place = input["before"] {
                    guard case .string(let text) = place, let mark = text.lastIndex(of: "#"),
                          let rowid = Int64(text[text.index(after: mark)...]) else {
                        return failure("invalid_args", "before must be the place a page's next gives; omit it for the newest.")
                    }
                    before = (String(text[..<mark]), rowid)
                } else { before = nil }
                func readExperiences(ownSessionOnly: Bool) async throws
                    -> (total: Int, items: [Experience], unreadable: [ExperienceStore.Unreadable], places: [(id: String, at: String, rowid: Int64)],
                        history: JSONValue?)? {
                    let conversation: String?
                    if ownSessionOnly {
                        guard let session = ChatToolSessionInjection.currentSession(turn: turn) else { return nil }
                        conversation = session
                    } else {
                        conversation = nil
                    }
                    return try await store.recordedExperiences(id: id, idPrefix: idPrefix, kind: kind, openOnly: openOnly,
                        conversation: conversation, before: before, skip: skip, byteBudget: pageBytes, limit: limit, history: id != nil)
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
                var shown = Set<String>()
                let items = try page.items.compactMap { experience -> JSONValue? in
                    guard !ownSessionOnly || currentSession.map({ session in
                        experience.addressedTo.contains("conversation:" + session) || experience.owes.values.contains { $0.to == "conversation:" + session }
                            || experience.evidence.contains(.init(source: "conversation", id: session))
                    }) == true else { return nil }
                    shown.insert(experience.id)
                    guard case .object(var fields) = try JSONValue.fromEncodable(experience) else { throw CocoaError(.coderInvalidValue) }
                    fields["open"] = .bool(experience.isOpen)
                    fields["face"] = try JSONValue.fromEncodable(experience.face)
                    fields["outcome"] = try JSONValue.fromEncodable(experience.outcome)
                    fields["happening"] = try JSONValue.fromEncodable(experience.happening)
                    fields.merge(AppRelaunch.receiptFields(experience, store: store)) { _, value in value }
                    if experience.id == id { fields["history"] = page.history }
                    return .object(fields)
                }
                let unreadable: [JSONValue] = page.unreadable.map { record in
                    if ownSessionOnly { return .object(["error": .string("The unreadable experience's conversation could not be verified.")]) }
                    return .object(["id": .string(record.id), "event": .int(record.seq), "error": .string(record.words)])
                }
                let (matched, next) = continued(input, total: page.total, skip: skip, rows: page.places.map {
                    (place: JSONValue.string($0.at + "#" + String($0.rowid)), disclosed: !ownSessionOnly || shown.contains($0.id))
                })
                var answer: [String: JSONValue] = ["status": .string(unreadable.isEmpty ? "ok" : "partial"), "of": .string(grain),
                    "matched_total": .int(Int64(matched)), "returned": .int(Int64(items.count)), "selected": .int(Int64(page.places.count)),
                    "has_more": .bool(next != nil), "items": .array(items), "unreadable": .array(unreadable), "effects": .string("none")]
                answer["next"] = next
                return .object(answer)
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
            let before: Int64?
            switch input["before"] {
            case nil: before = nil
            case .int(let value)? where value > 0: before = value
            default: return failure("invalid_args", "before must be the detail seq a page's next gives; omit it for the newest.")
            }
            func readDetails(ownSessionOnly: Bool) async throws -> (total: Int, items: [ExperienceStore.Detail], scopeUnchecked: Bool)? {
                var query = ExperienceStore.DetailQuery(sources: source.map { [$0] },
                    subjects: subject.map { [$0] }, kinds: kind.map { [$0] }, from: since,
                    before: before, limit: limit, newestFirst: true, subjectPrefix: subjectPrefix)
                query.offset = skip
                query.byteBudget = pageBytes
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
            var items: [JSONValue] = [], gaps: [JSONValue] = [], shown = Set<Int64>()
            if page.scopeUnchecked {
                gaps.append(.object(["error": .string("Unreadable detail JSON left conversation coverage unchecked.")]))
            }
            for detail in page.items {
                var fields: [String: JSONValue] = ["seq": .int(detail.seq), "at": .string(NativeTimestampFormat.fractionalZulu(detail.at)),
                    "source": .string(detail.source), "kind": .string(detail.kind), "subject": .string(detail.subject),
                    "once": try JSONValue.fromEncodable(detail.once)]
                let isConsent = detail.source == "trust" && detail.kind == "consent"
                if detail.row.count > wholeRowBytes, !ownSessionOnly, !isConsent {
                    fields["row_clipped"] = .string(clipped(detail.row))
                    fields["clipped"] = .bool(true)
                    fields["row_bytes"] = .int(Int64(detail.row.count))
                    items.append(.object(fields))
                    shown.insert(detail.seq)
                    continue
                }
                do {
                    guard detail.row.count <= wholeRowBytes else {
                        throw ExperienceStore.DetailError.tooLarge(detail.kind, detail.row.count)
                    }
                    let row = try JSONValue.parse(detail.row)
                    let session = isConsent
                        ? row.objectValue?["origin"]?.objectValue?["session_id"] : row.objectValue?["sessionId"]
                    guard !ownSessionOnly || currentSession.map({
                        session == .string($0)
                    }) == true else { continue }
                    if isConsent { _ = try SecurityCenter.receiptSummary(row) }
                    fields["row"] = row
                    items.append(.object(fields))
                    shown.insert(detail.seq)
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
            let (matched, next) = continued(input, total: page.total, skip: skip, rows: page.items.map {
                (place: JSONValue.int($0.seq), disclosed: !ownSessionOnly || shown.contains($0.seq))
            })
            var answer: [String: JSONValue] = ["status": .string(gaps.isEmpty ? "ok" : "partial"), "of": .string(grain),
                "matched_total": .int(Int64(matched)), "returned": .int(Int64(items.count)), "selected": .int(Int64(page.items.count)),
                "has_more": .bool(next != nil), "items": .array(items), "gaps": .array(gaps), "effects": .string("none")]
            answer["next"] = next
            return .object(answer)
        } catch {
            return ownedFailure(error, code: "record_unreadable", owner: "experiences/experiences.sqlite",
                instruction: "Inspect the experience store's cause with Doctor; an unreadable record does not establish missing history.",
                next: ["action": .string("doctor.run")], effects: .none)
        }
    }
}
