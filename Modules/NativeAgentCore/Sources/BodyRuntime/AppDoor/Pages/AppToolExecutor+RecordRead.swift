import SenseCore
import MindCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+RecordRead.swift` | Scoped history pages with indexed dispatch action filtering and forward review of committed trace evidence for an open assignment |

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

    private static func readableRow(_ detail: ExperienceStore.Detail) -> Data {
        guard detail.source == "trace", detail.kind == "tool.dispatch", let row = try? JSONValue.parse(detail.row) else { return detail.row }
        let stripped = TurnTracePersistLane.withoutCalled(row: row)
        guard stripped != row, let data = try? stripped.serializedData(pretty: false) else { return detail.row }
        return data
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

    private static func workReview(_ input: [String: JSONValue], turn: Turn, store: ExperienceStore, root: URL, limit: Int) async throws -> JSONValue {
        guard input["of"] == .string("details"), input["source"] == nil || input["source"] == .string("trace"),
              let kind = input["kind"]?.stringValue, DeskReview.accepts(kind),
              let handle = input["review_for"]?.stringValue?.trimmedNonEmpty else {
            return failure("invalid_args", "Use of:details, review_for (an open Desk handle) and one trace kind.")
        }
        guard !turn.untrustedSteering else { return failure("scope", "A work review requires access across conversations.") }
        let state = try await DeskStore(dataRoot: root).liveState()
        let ref = DeskState.reference(handle)
        guard let item = state.items.first(where: { $0.handle == ref || $0.alias == ref }), !item.status.isTerminal else {
            return failure("invalid_args", "An open Desk item is required for review_for.")
        }
        guard let build = NativeAgentBuildIdentity.current.sourceContentID else {
            return failure("build_unavailable", "The running build cannot be identified for this review.")
        }
        let scope = try DeskReview.scope(of: item, build: build)
        let operations = turn[DoorOperations.self]
        let prior = item.notes.reversed().lazy.compactMap(\.review).first { $0.kind == kind }
        let after: DeskReview?
        let continuing = input["review_page"] != nil
        if continuing {
            guard let id = input["review_page"]?.stringValue, let operations, operations.turnID == turn.id,
                  let page = operations.offered(id), page.handle == item.handle, page.revision == item.updatedAt,
                  page.review.kind == kind, page.review.scope == scope else {
                return failure("review_changed", "This page no longer belongs to the current work. Read again without review_page.")
            }
            after = page.review
        } else {
            after = prior?.scope == scope ? prior : nil
        }
        let page = try await store.recordedReview(kind: kind, after: after.map { ($0.through, $0.anchor) },
                                                  limit: limit, byteBudget: pageBytes)
        try Task.checkCancellation()
        guard !turn.untrustedSteering else { return failure("scope", "The review scope changed while reading.") }
        if continuing, page.lostAnchor { return failure("review_changed", "Evidence expired while paging. Start a fresh retained review.") }
        var rows: [JSONValue] = [], gaps: [JSONValue] = []
        for detail in page.items {
            let bytes = readableRow(detail)
            var fields: [String: JSONValue] = [
                "seq": .int(detail.seq), "subject": .string(detail.subject), "kind": .string(kind),
                "source": .string(detail.source), "at": .string(NativeTimestampFormat.fractionalZulu(detail.at)),
            ]
            if bytes.count > wholeRowBytes {
                fields["row_clipped"] = .string(clipped(bytes))
                fields["clipped"] = .bool(true)
                fields["row_bytes"] = .int(Int64(bytes.count))
            } else if let row = try? JSONValue.parse(bytes) {
                fields["row"] = row
            } else {
                gaps.append(.object(["seq": .int(detail.seq), "error": .string("Unreadable evidence. Acknowledging this page moves past it.")]))
                continue
            }
            rows.append(.object(fields))
        }
        let more = page.items.count < page.total
        var result: [String: JSONValue] = [
            "status": .string(gaps.isEmpty ? "ok" : "partial"), "effects": .string("none"), "of": .string("details"),
            "review_for": .string(item.handle), "kind": .string(kind), "items": .array(rows), "gaps": .array(gaps),
            "matched_total": .int(Int64(page.total)), "returned": .int(Int64(rows.count)), "selected": .int(Int64(page.items.count)),
            "has_more": .bool(more), "coverage": .string("Committed records only. Later results, including for earlier turns, remain open.")
        ]
        if page.lostAnchor || prior != nil && after == nil {
            result["review_reset"] = .string(page.lostAnchor ? "Earlier evidence expired. Only retained history is available."
                : "The work or build changed. Review starts with retained history.")
        } else if let after {
            result["after_seq"] = .int(after.through)
        } else {
            result["coverage_start"] = .string("first retained match")
        }
        if let last = page.items.last {
            let review = DeskReview(kind: kind, scope: scope, through: last.seq, anchor: last.reviewAnchor)
            let offered = DoorOperations.ReviewedPage(handle: item.handle, alias: item.alias, revision: item.updatedAt, review: review)
            guard let operations, operations.turnID == turn.id, turn.doorPreview == nil, let id = operations.offer(offered) else {
                result["status"] = .string("partial")
                result["gaps"] = .array([.object(["error": .string("Review requires an active turn with room to hold the page. No progress saved.")])])
                return .object(result)
            }
            result["review_id"] = .string(id)
            result["through_seq"] = .int(last.seq)
            if more {
                result["next"] = .object(["of": .string("details"), "review_for": .string(item.handle), "kind": .string(kind),
                                          "limit": .int(Int64(limit)), "review_page": .string(id)])
            }
        }
        return .object(result)
    }

    @concurrent private static func readRecord(_ input: [String: JSONValue], root: URL, turn: Turn) async -> JSONValue {
        guard case .string(let grain)? = input["of"], ["experiences", "details"].contains(grain) else {
            return failure("invalid_args", "record.read requires of:experiences or of:details.")
        }
        let filters: Set<String> = grain == "experiences" ? ["id", "id_prefix", "kind", "open_only", "since"]
            : ["subject", "subject_prefix", "kind", "source", "action", "since"]
        let reviewing = input["review_for"] != nil || input["review_page"] != nil
        let accepted: Set<String> = reviewing ? ["of", "review_for", "kind", "source", "limit", "review_page"]
            : filters.union(["of", "limit", "before", "skip"])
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
        let since: Date?
        if let text = input["since"]?.stringValue {
            guard let date = NativeTimestampFormat.parseISO8601FractionalFirst(text) else {
                return failure("invalid_args", "since must be an ISO 8601 timestamp with a timezone.")
            }
            since = date
        } else { since = nil }
        do {
            try Task.checkCancellation()
            let store = ExperienceStore.at(root)
            if reviewing {
                return try await workReview(input, turn: turn, store: store, root: root, limit: limit)
            }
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
                        conversation: conversation, since: since, before: before, skip: skip, byteBudget: pageBytes, limit: limit, history: id != nil)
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
                lazy var names = ChatTranscriptEvidenceRendering.contactNames(dataRoot: root)
                let items = try page.items.compactMap { experience -> JSONValue? in
                    guard !ownSessionOnly || currentSession.map({ session in
                        experience.addressedTo.contains("conversation:" + session) || experience.owes.values.contains { $0.to == "conversation:" + session }
                            || experience.evidence.contains(.init(source: "conversation", id: session))
                    }) == true else { return nil }
                    shown.insert(experience.id)
                    guard case .object(var fields) = try JSONValue.fromEncodable(experience) else { throw CocoaError(.coderInvalidValue) }
                    ChatTranscriptEvidenceRendering.resolveAttributionNames(in: &fields, names: names)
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
            let action = input["action"]?.stringValue
            if let action {
                guard action.trimmedNonEmpty == action,
                      input["kind"] == nil || input["kind"] == .string("tool.dispatch"),
                      input["source"] == nil || input["source"] == .string("trace") else {
                    return failure("invalid_args", "action takes an exact receipt action for trace tool.dispatch details only.")
                }
            }
            let source = action == nil ? input["source"]?.stringValue : "trace"
            let subject = input["subject"]?.stringValue, kind = input["kind"]?.stringValue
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
                query.dispatchAction = action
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
                let scope = ownSessionOnly ? "conversation" : "dispatch action"
                gaps.append(.object(["error": .string("Unreadable detail JSON left \(scope) coverage unchecked.")]))
            }
            for detail in page.items {
                let shownRow = Self.readableRow(detail)
                var fields: [String: JSONValue] = ["seq": .int(detail.seq), "at": .string(NativeTimestampFormat.fractionalZulu(detail.at)),
                    "source": .string(detail.source), "kind": .string(detail.kind), "subject": .string(detail.subject),
                    "once": try JSONValue.fromEncodable(detail.once)]
                let isConsent = detail.source == "trust" && detail.kind == "consent"
                if shownRow.count > wholeRowBytes, !ownSessionOnly, !isConsent {
                    fields["row_clipped"] = .string(clipped(shownRow))
                    fields["clipped"] = .bool(true)
                    fields["row_bytes"] = .int(Int64(shownRow.count))
                    items.append(.object(fields))
                    shown.insert(detail.seq)
                    continue
                }
                do {
                    guard shownRow.count <= wholeRowBytes else {
                        throw ExperienceStore.DetailError.tooLarge(detail.kind, shownRow.count)
                    }
                    let row = try JSONValue.parse(shownRow)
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
