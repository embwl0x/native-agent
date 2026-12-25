import SenseCore
import MindCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+RecordRead.swift` | `record.read`: Live turn notebook or a historical count, grouping and page of the agent's own record |

extension AppToolExecutor {
    @MainActor
    func runRecordRead(input: [String: JSONValue], turn: Turn, reach: Reach) async -> JSONValue {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        return await Self.readRecord(input, root: root, turn: turn, reach: reach)
    }

    private static let pageRows = 200
    private static let pageBytes = 256 << 10
    private static let wholeRowBytes = ProviderToolResultRecoveryStore.maxBodyUTF8Bytes - (64 << 10)

    private static func ownSession(asked: String?, turn: Turn) -> String? {
        guard let session = ChatToolSessionInjection.currentSession(turn: turn), asked == nil || asked == session else { return nil }
        return session
    }

    private static func told(_ tally: ExperienceStore.Tally, of grain: String, by facet: ExperienceStore.Facet?, skip: Int,
                             reach: Reach) -> RecordReading {
        var answer = RecordReading(of: grain, matchedTotal: max(0, tally.count - skip), first: tally.first, last: tally.last)
        guard let facet else { return answer }
        let shown = tally.groups.prefix(reach.rows(nil, usual: 50, most: 50))
        answer.by = facet.rawValue
        answer.groups = shown.map { .init(value: $0.value ?? "not known", count: $0.count, first: $0.first, last: $0.last) }
        if shown.count < tally.groups.count { answer.groupsOmitted = tally.groups.count - shown.count }
        return answer
    }

    private static func continued(_ input: [String: JSONValue], kind: String?, total: Int, skip: Int,
                                  rows: [(place: JSONValue, disclosed: Bool)]) -> [String: JSONValue]? {
        guard max(0, total - skip) > rows.count else { return nil }
        var next = input.filter { !$0.key.hasPrefix("__") && $0.key != "by" }
        next["kind"] = kind.map(JSONValue.string)
        let trailing: Int
        if let last = rows.lastIndex(where: { $0.disclosed }) {
            next["before"] = rows[last].place
            trailing = rows.count - 1 - last
        } else {
            trailing = skip + rows.count
        }
        next["skip"] = trailing > 0 ? JSONValue.int(Int64(trailing)) : nil
        return next
    }

    private static let quiet: [String: JSONValue] = ["effects": .string("none")]

    private static func readableRow(_ detail: ExperienceStore.Detail) throws -> (JSONValue?, Data) {
        guard detail.source == "trace", detail.kind == "llm.call" || detail.kind == "tool.dispatch" else {
            return (nil, detail.row)
        }
        let row = try JSONValue.parse(detail.row)
        if detail.kind == "llm.call" {
            guard case .object(var fields) = row else { throw CocoaError(.coderInvalidValue) }
            fields["planReading"] = nil
            let safe = JSONValue.object(fields)
            return (safe, try safe.serializedData(pretty: false))
        }
        let safe = TurnTracePersistLane.withoutCalled(row: row)
        return (safe, safe == row ? detail.row : try safe.serializedData(pretty: false))
    }

    private static func effect(_ row: JSONValue) -> JSONValue {
        let fields = row.objectValue ?? [:], payload = fields["payload"]?.objectValue ?? [:]
        let receipt = payload["receipt"]?.objectValue ?? [:], account = fields["actAccount"]?.objectValue
        let result = receipt["resultReceipt"]?.objectValue, outcome = account?["outcome"]?.objectValue
        let outputs = account?[MemoryManagerAct.aboutKey]?.arrayValue?.filter {
            $0.objectValue?["changed"] == .bool(true) || receipt["action"] == .string("reply.attach")
        }
        var effect: [String: JSONValue] = ["receipt": payload["receipt"] ?? .string("unavailable"),
            "effects": outcome?["effects"] ?? result?["effects"] ?? (ActDid(in: receipt) == .looked ? .string("none") : .string("unknown"))]
        if let outputs, !outputs.isEmpty { effect["outputs"] = .array(outputs) }
        else { effect["outputs"] = outcome?["outputs"] ?? .string("unrecorded") }
        effect["left_behind"] = outcome?["left_behind"]
        effect["side_effects"] = outcome?["side_effects"]
        effect["status"] = payload["status"]
        return TurnTraceRedactor.redactValue(.object(effect))
    }

    private static func account(_ row: JSONValue) -> JSONValue? {
        guard let fields = row.objectValue, let act = fields["actAccount"] else { return nil }
        return .object(fields.filter { ["turnId", "sessionId", "surface"].contains($0.key) }.merging(["actAccount": act]) { value, _ in value })
    }

    private static func clipped(_ row: Data) -> String {
        let text = String(decoding: row, as: UTF8.self).unicodeScalars
        var bytes = 0, end = text.startIndex
        for index in text.indices {
            bytes += text[index].jsonTextBytes
            guard bytes <= wholeRowBytes else { break }
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    @concurrent private static func readRecord(_ input: [String: JSONValue], root: URL, turn: Turn, reach: Reach) async -> JSONValue {
        let pageBytes = max(Self.pageBytes, reach.bytes(Self.pageBytes) / 4 * 3)
        guard let question = RecordQuestion.resolve(input) else {
            return failure("invalid_args", "Choose of:experiences, of:details or of:notebook.")
        }
        let grain = question.rawValue
        var normalized = input
        normalized["of"] = .string(grain)
        if question == .details, let prefix = normalized.removeValue(forKey: "id_prefix") {
            guard normalized["message_id"] == nil else { return failure("invalid_args", "Give message_id once, as one id or a list.") }
            normalized["message_id"] = prefix
        }
        if case .string(let date)? = normalized["before"], !date.contains("#"), TraceFilters.time(date, end: true) != nil {
            guard normalized["until"] == nil else { return failure("invalid_args", "Give one end time in until.") }
            normalized["before"] = nil
            normalized["until"] = .string(date)
        }
        let input = normalized
        let accepted = question.accepted
        let misplaced = input.keys.filter { !$0.hasPrefix("__") && !accepted.contains($0) }.sorted()
        if question == .notebook {
            guard misplaced.isEmpty else { return failure("invalid_args", "My live turn notebook takes of:notebook alone.") }
            do {
                try TraceFilters.requireGlobalRead("record.read of:notebook", turn: turn)
                try Task.checkCancellation()
                let values = try AttentionNotebook.read(dataRoot: root)
                let answer = RecordReading(of: grain, matchedTotal: values.count, notebook: TurnTraceRedactor.redactValue(.object(values)))
                let result = try answer.answer(status: "ok", quiet)
                try TraceFilters.requireGlobalRead("record.read of:notebook", turn: turn)
                return result
            } catch {
                return ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none)
            }
        }
        guard misplaced.isEmpty else {
            let other = question == .details ? "experiences" : "details"
            return failure("invalid_args", "\(misplaced.joined(separator: ", ")) applies to of:\(other) only.")
        }
        for key in accepted.subtracting(["of", "limit", "before", "skip", "message_id", "open_only"]) where input[key] != nil {
            guard case .string? = input[key] else { return failure("invalid_args", "\(key) must be a string; omit it to leave it unfiltered.") }
        }
        let facets = question.facets
        let by = input["by"]?.stringValue.flatMap(ExperienceStore.Facet.init(rawValue:))
        guard input["by"] == nil || by.map({ facets.contains($0) }) == true else {
            return failure("invalid_args", "\(grain) group by \(facets.map(\.rawValue).joined(separator: ", ")). For other facets use of:details.")
        }
        let limit: Int, rows = ["limit", "id", "message_id", "before", "skip"].contains { input[$0] != nil }
        switch input["limit"] {
        case nil: limit = reach.rows(nil, usual: 20, most: pageRows)
        case .int(let value)? where value > 0: limit = reach.rows(Int(value), usual: 20, most: pageRows)
        default: return failure("invalid_args", "limit must be a positive integer; omit it for the count alone.")
        }
        let skip: Int
        switch input["skip"] {
        case nil: skip = 0
        case .int(let value)? where value >= 0 && value <= Int64(Int32.max): skip = Int(value)
        default: return failure("invalid_args", "skip must be the non-negative count a page's next gives; omit it to start at before.")
        }
        var moments: [String: Date] = [:]
        for key in ["since", "until"] {
            guard let text = input[key]?.stringValue else { continue }
            guard let date = TraceFilters.time(text, end: key == "until") else {
                return failure("invalid_args", "\(key) takes today, yesterday, this week, a day such as 2026-12-22, or an ISO 8601 time with a timezone.")
            }
            moments[key] = date
        }
        let since = moments["since"], until = moments["until"]
        let conversation = input["conversation"]?.stringValue, status = input["status"]?.stringValue
        let action = input["action"]?.stringValue, did = input["did"]?.stringValue
        let source = input["source"]?.stringValue, subject = input["subject"]?.stringValue
        let subjectPrefix = input["subject_prefix"]?.stringValue
        guard action == nil || action?.trimmedNonEmpty == action else { return failure("invalid_args", "action takes one exact action.") }
        do {
            try Task.checkCancellation()
            let store = ExperienceStore.at(root)
            if question == .experiences {
                let kind: Experience.Kind?
                let acts = action != nil || by == .action
                let happenings = source != nil || by == .source
                if let text = input["kind"]?.stringValue {
                    guard let value = Experience.Kind(rawValue: text) else {
                        return failure("invalid_args", "Experience kind must be heard, answer, act, decision, run, message, happening or thought.")
                    }
                    kind = value
                } else { kind = acts ? .act : happenings ? .happening : nil }
                guard (!acts || kind == .act) && (!happenings || kind == .happening) else {
                    return failure("invalid_args", "Experiences have action on act and source on happening.")
                }
                guard input["open_only"] == nil || input["open_only"]?.boolValue != nil else {
                    return failure("invalid_args", "open_only must be a boolean.")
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
                    -> (tally: ExperienceStore.Tally, items: [Experience], unreadable: [ExperienceStore.Unreadable], places: [(id: String, at: String, rowid: Int64)],
                        history: JSONValue?)? {
                    var query = ExperienceStore.ExperienceQuery(id: id)
                    (query.idPrefix, query.kind, query.openOnly) = (idPrefix, kind, input["open_only"] == .bool(true))
                    query.facets[.status] = status
                    query.facets[.action] = action
                    query.facets[.source] = source
                    query.facets[.subject] = subject
                    query.subjectPrefix = subjectPrefix
                    query.about = input["about"]?.stringValue
                    (query.conversation, query.since, query.until, query.by) = (conversation, since, until, by)
                    if ownSessionOnly {
                        guard let session = Self.ownSession(asked: conversation, turn: turn) else { return nil }
                        query.conversation = session
                    }
                    return try await store.recordedExperiences(query, rows: rows, before: before, skip: skip, byteBudget: pageBytes,
                                                               limit: limit, history: id != nil)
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
                    return try RecordReading(of: grain, matchedTotal: 0, items: [], returned: 0, hasMore: false).answer(status: "ok", quiet)
                }
                var answer = Self.told(page.tally, of: grain, by: by, skip: skip, reach: reach)
                guard rows else { return try answer.answer(status: "ok", quiet) }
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
                let unreadable = page.unreadable.map { record in
                    ownSessionOnly ? RecordGap(error: "The unreadable experience's conversation could not be verified.")
                        : RecordGap(error: record.words, id: record.id, event: record.seq)
                }
                let next = continued(input, kind: kind?.rawValue, total: page.tally.count, skip: skip, rows: page.places.map {
                    (place: JSONValue.string($0.at + "#" + String($0.rowid)), disclosed: !ownSessionOnly || shown.contains($0.id))
                })
                (answer.items, answer.returned, answer.selected) = (items, items.count, page.places.count)
                (answer.hasMore, answer.next) = (next != nil, next)
                answer.gaps = unreadable.isEmpty ? nil : unreadable
                return try answer.answer(status: unreadable.isEmpty ? "ok" : "partial", quiet)
            }
            var references: [ExperienceStore.MessageTurn] = []
            if let value = input["message_id"] {
                let given = value.arrayValue ?? [value]
                var seen = Set<ExperienceStore.MessageTurn>()
                for item in given {
                    guard let raw = (item.objectValue?["message_id"] ?? item).nonblankString else {
                        return failure("invalid_args", "message_id takes one or more messages or nonblank ids.")
                    }
                    guard let place = HistoryPlace(reference: raw, session: item.objectValue?["session_id"]?.nonblankString) else {
                        return failure("invalid_args", "Name one message in one conversation per reference.")
                    }
                    let ref = place.reference
                    if seen.insert(ref).inserted { references.append(ref) }
                }
                guard !references.isEmpty else { return failure("invalid_args", "Give at least one message.") }
            }
            let messages = references
            guard did == nil || did.flatMap(ActDid.init(rawValue:)) != nil else {
                return failure("invalid_args", "did is \(ActDid.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            var kind = input["kind"]?.stringValue
            if !messages.isEmpty {
                guard kind == nil || kind == "tool.dispatch" else { return failure("invalid_args", "message_id reads tool.dispatch details.") }
                kind = "tool.dispatch"
            }
            let said: [ExperienceStore.Facet?] = [action == nil ? nil : .action, did == nil ? nil : .did, by]
            for case let facet? in said {
                guard let only = facet.onlyKind else { continue }
                guard kind == nil || kind == only else {
                    return failure("invalid_args", "\(facet.rawValue) is said by \(only) details, not by \(kind ?? "").")
                }
                kind = only
            }
            let before: Int64?
            switch input["before"] {
            case nil: before = nil
            case .int(let value)? where value > 0: before = value
            default: return failure("invalid_args", "before must be the detail seq a page's next gives; omit it for the newest.")
            }
            func readDetails(ownSessionOnly: Bool) async throws
                -> (tally: ExperienceStore.Tally, items: [ExperienceStore.Detail], scopeUnchecked: Bool, messages: [ExperienceStore.MessageTurn])? {
                var query = ExperienceStore.DetailQuery(sources: source.map { [$0] },
                    subjects: subject.map { [$0] }, kinds: kind.map { [$0] }, from: since, through: until,
                    before: before, limit: limit, newestFirst: true, subjectPrefix: subjectPrefix)
                query.dispatchAction = action
                query.conversation = conversation
                query.about = input["about"]?.stringValue
                query.facets[.status] = status
                query.facets[.did] = did
                query.by = by
                query.liveCalls = ChatToolDispatchTracer.liveCalls
                query.offset = skip
                query.byteBudget = pageBytes
                if ownSessionOnly {
                    guard let session = Self.ownSession(asked: conversation, turn: turn) else { return nil }
                    query.conversation = session
                }
                let links = try await ChatHistoryIndex.shared(dataRoot: root).messageTurns(messages, conversation: query.conversation)
                return try await store.recordedCalls(query, messages: links, rows: rows)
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
                return try RecordReading(of: grain, matchedTotal: 0, items: [], returned: 0, hasMore: false).answer(status: "ok", quiet)
            }
            let currentSession = ownSessionOnly ? ChatToolSessionInjection.currentSession(turn: turn) : nil
            var items: [JSONValue] = [], gaps: [RecordGap] = [], shown = Set<Int64>()
            if page.scopeUnchecked { gaps.append(RecordGap(error: "Unreadable detail JSON left coverage unchecked.")) }
            var answer = Self.told(page.tally, of: grain, by: by, skip: skip, reach: reach)
            if !messages.isEmpty {
                answer.messages = page.messages
                if page.messages.contains(where: { $0.issue != nil }) {
                    gaps.append(RecordGap(error: "Some messages lack matching evidence. See messages."))
                }
            }
            let kept = Date().addingTimeInterval(-ExperienceStore.detailHorizon)
            if since.map({ $0 < kept }) ?? true { answer.keptFrom = NativeTimestampFormat.fractionalZulu(kept) }
            guard rows else {
                answer.gaps = gaps.isEmpty ? nil : gaps
                return try answer.answer(status: gaps.isEmpty ? "ok" : "partial", quiet)
            }
            for detail in page.items {
                var told = RecordDetail(seq: detail.seq, at: NativeTimestampFormat.fractionalZulu(detail.at), source: detail.source,
                                        kind: detail.kind, subject: detail.subject, once: detail.once)
                let isConsent = detail.source == "trust" && detail.kind == "consent"
                do {
                    let (parsed, shownRow) = try readableRow(detail)
                    if shownRow.count > wholeRowBytes, !ownSessionOnly, !isConsent {
                        (told.rowClipped, told.clipped, told.rowBytes) = (clipped(shownRow), true, shownRow.count)
                        items.append(.object(try told.fields()))
                        shown.insert(detail.seq)
                        continue
                    }
                    guard shownRow.count <= wholeRowBytes else {
                        throw ExperienceStore.DetailError.tooLarge(detail.kind, shownRow.count)
                    }
                    let row = try parsed ?? JSONValue.parse(shownRow)
                    let session = isConsent
                        ? row.objectValue?["origin"]?.objectValue?["session_id"] : row.objectValue?["sessionId"]
                    guard !ownSessionOnly || currentSession.map({
                        session == .string($0)
                    }) == true else { continue }
                    if isConsent { _ = try SecurityCenter.receiptSummary(row) }
                    told.row = !messages.isEmpty ? Self.effect(row) : reach.isCode || page.items.count == 1 ? row : Self.account(row) ?? row
                    items.append(.object(try told.fields()))
                    shown.insert(detail.seq)
                } catch {
                    if ownSessionOnly {
                        gaps.append(RecordGap(error: "The unreadable detail's conversation could not be verified."))
                        continue
                    }
                    gaps.append(RecordGap(error: error.localizedDescription, detail: told, remedy: Repair.remedy(owner: "experiences/experiences.sqlite",
                        nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("doctor.run")])]), tap: nil)))
                }
            }
            if ownSessionOnly, shown.count != page.items.count {
                answer.messages = answer.messages?.map { $0.disclosing(shown) }
            }
            let next = continued(input, kind: kind, total: page.tally.count, skip: skip, rows: page.items.map {
                (place: JSONValue.int($0.seq), disclosed: !ownSessionOnly || shown.contains($0.seq))
            })
            (answer.items, answer.returned, answer.selected) = (items, items.count, page.items.count)
            (answer.hasMore, answer.next) = (next != nil, next)
            answer.gaps = gaps.isEmpty ? nil : gaps
            return try answer.answer(status: gaps.isEmpty ? "ok" : "partial", quiet)
        } catch {
            return ownedFailure(error, code: "record_unreadable", owner: "experiences/experiences.sqlite",
                instruction: "Inspect the experience store's cause with Doctor; an unreadable record does not establish missing history.",
                next: ["action": .string("doctor.run")], effects: .none)
        }
    }
}
