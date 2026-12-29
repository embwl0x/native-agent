import SenseCore
import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `NativeAgentEngine+MemoriesFace.swift` | Owner-backed memory facts, row calls, review levers, search and refresh |

extension NativeAgentEngine {
    @concurrent func memoriesPacket(surface: String? = nil) async throws -> PartFaces.Packet {
        let now = Date()
        let epoch = UInt64(now.timeIntervalSince1970 * 1000)
        var facts: [String: JSONValue] = [:]
        var keys = Self.memoryPageKeys
        var memoryLevers: [String: PartFace.Row] = [:]
        var memoryOrder: [String] = []
        var proposalLevers: [PartFace.Row] = []
        var kept: [MindCore.MemoryRecord]?
        var all: KeptMemories?
        do {
            let reading = try await keptMemories(surface: surface, now: now)
            kept = reading.shown
            all = reading
        }
        catch is CancellationError { throw CancellationError() }
        catch { facts["kept"] = .object(["state": .string("unavailable"), "reason": .string(error.localizedDescription)]) }
        await memory.refreshSearch(surface: surface)
        try Task.checkCancellation()
        let search = await memory.searchSnapshot(surface: surface)
        let query = search.query
        var found: [MindCore.MemoryRecord]?
        var searchFailure: String?
        if let query, query.count >= 3 {
            if let results = search.results {
                do { found = try await memory.activeMemories(ids: results.map(\.id)).filter { permitsMemory($0, surface: surface) } }
                catch is CancellationError { throw CancellationError() }
                catch { searchFailure = error.localizedDescription }
            }
        }
        try Task.checkCancellation()
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, (kept ?? []).map(\.extras) + (found ?? []).map(\.extras))
        let person = MemoryDataProvenance.toldByPerson(dataRoot: dataRoot).by
        func memories(_ records: [MindCore.MemoryRecord]) -> JSONValue {
            .array(records.map { record -> JSONValue in
                keys["memory:" + record.id] = Self.memoryKey(record)
                if memoryLevers[record.id] == nil {
                    memoryOrder.append(record.id)
                    let excerpt = TodayWords.line(ContextSecretContentPolicy.redactedFragment(record.wording), limit: 96)
                    memoryLevers[record.id] = .init(id: "memory:" + record.id, title: excerpt.isEmpty ? "An empty note" : excerpt,
                        actions: [Self.forgetLever(record.id)])
                }
                return memoriesFact(record, trust: trust, person: person, now: now)
            })
        }
        func unavailable(_ reason: String) -> JSONValue { .object(["state": .string("unavailable"), "reason": .string(reason)]) }

        if PresentationMemory.permits(surface) {
            do {
                let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
                let choices = try await storage.presentationMemories()
                let matches = choices.filter { choice in
                    guard let query, query.count >= 3 else { return true }
                    return choice.matches(query)
                }
                facts["hands"] = .object(["state": .string("available"), "total": .int(Int64(choices.count)),
                    "memories": .array(matches.map { choice -> JSONValue in
                        let row = MemoriesFaceTarget.memory(choice.id)
                        keys[row.row] = .object(["open": .string(row.link)])
                        memoryOrder.append(choice.id)
                        memoryLevers[choice.id] = .init(id: row.row, title: ContextSecretContentPolicy.redactedFragment(choice.title),
                            actions: [Self.forgetLever(choice.id)])
                        return Self.memoryFact(choice)
                    })])
            } catch is CancellationError { throw CancellationError() }
            catch { facts["hands"] = unavailable(error.localizedDescription) }
        }
        if let kept, let all {
            facts["kept"] = .object(all.facts.merging(["state": .string("available"), "memories": memories(kept)]) { own, _ in own })
            keys.merge(KeptMemories.keys) { own, _ in own }
        }
        do {
            let waiting = try await memory.proposals(status: "pending").filter { permitsProposal($0, surface: surface) }
            facts["waiting"] = .object(["state": .string("available"), "proposals": .array(waiting.map { proposal -> JSONValue in
                let title = ContextSecretContentPolicy.redactedFragment(proposal.wording)
                let row = MemoriesFaceTarget.proposal(proposal.id)
                proposalLevers.append(.init(id: row.row, title: title, at: ContextSecretContentPolicy.redactedFragment(proposal.createdAt),
                    tone: .attention, open: surface == nil ? row.link : nil, actions: Self.reviewLevers(proposal.id)))
                return Self.memoryFact(waiting: proposal)
            })])
        }
        catch is CancellationError { throw CancellationError() }
        catch { facts["waiting"] = unavailable(error.localizedDescription) }
        await memory.refreshRejectedHistory()
        let statusFailures = await memory.refreshStatuses()
        try Task.checkCancellation()

        facts["query"] = faceText(query.flatMap { $0.isEmpty ? nil : $0 })

        if let query, query.count >= 3 {
            var records: JSONValue = .null
            if let found { records = .object(["state": .string("available"), "memories": memories(found)]) }
            if let searchFailure { records = unavailable(searchFailure) }
            facts["search"] = .object(["records": records, "error": faceText(search.error), "loading": .bool(search.loading),
                "resultQuery": faceText(search.resultQuery)])
            keys["search"] = .object(["actions": .array([PageKeyAction.calls("clear", "memories.search", ["value": .string("")]).json])])
        } else { facts["search"] = .null }

        let rejected = await MainActor.run { (memory.rejectedHistoryError, memory.rejectedProposals) }
        if let error = rejected.0 { facts["rejected"] = unavailable(error) }
        else {
            facts["rejected"] = .object(["state": .string("available"), "proposals": .array(rejected.1.filter {
                permitsProposal($0, surface: surface)
            }.map { proposal -> JSONValue in
                keys["rejected:" + proposal.id] = .object(["open": .string(MemoriesFaceTarget.rejected(proposal.id).link)])
                return Self.memoryFact(rejected: proposal)
            })])
        }
        let weeks = (this: MemoryRecoveryReadout.isoWeek(), last: MemoryRecoveryReadout.isoWeek(ago: 1))
        do {
            let lessons = try await MemoryRecoveryReadout.misses(dataRoot: dataRoot, weeks: [weeks.this, weeks.last], surface: surface)
            facts["misses"] = .object(["state": .string("available"), "lessons": .array(lessons.map { lesson in
                .object(["lesson": .string(lesson.lesson), "thisWeek": .int(Int64(lesson.count(week: weeks.this))),
                         "lastWeek": .int(Int64(lesson.count(week: weeks.last))),
                         "latest": lesson.misses.first.map { miss in
                             JSONValue.object(["text": .string(miss.text), "at": .string(miss.at)])
                         } ?? JSONValue.null])
            })])
        }
        catch is CancellationError { throw CancellationError() }
        catch { facts["misses"] = unavailable(error.localizedDescription) }
        facts["statusFailures"] = .array(statusFailures.map { failure in
            .object(["endpoint": .string(failure.endpoint), "label": .string(failure.label), "reason": .string(failure.error.localizedDescription)])
        })
        facts["total"] = all.map { JSONValue.int(Int64($0.total)) } ?? .null
        facts["keys"] = .object(keys)
        let keyLevers = [PartFace.Section(id: "waiting", title: "Waiting for you", style: .list, rows: proposalLevers),
                         PartFace.Section(id: "kept", title: "What I've kept", style: .list, rows: memoryOrder.compactMap { memoryLevers[$0] })]
        return PartFaces.Packet(facts: memoryPageFacts(facts), epoch: epoch, keyLevers: keyLevers)
    }

    func permitsMemory(_ record: MindCore.MemoryRecord, surface: String?) -> Bool {
        guard let surface else { return true }
        return MemoryRecordDisclosurePolicy.classify(record)?.permits(surface: surface, personaID: nil) == true
    }

    private func permitsProposal(_ proposal: ProposalRecord, surface: String?) -> Bool {
        guard let surface else { return true }
        return MemoryRecordDisclosurePolicy.classify(personaID: proposal.personaId, status: "active", lifecycle: nil,
            tags: nil, metadata: proposal.metadata)?.permits(surface: surface, personaID: nil) == true
    }

    nonisolated static func memoryKey(_ record: MindCore.MemoryRecord) -> JSONValue {
        let id = PartFace.Value.string(record.id)
        let pin: PageKeyAction = record.pinned == true ? .calls("unpin", "memory.rewrite", ["id": id, "pinned": .bool(false)])
            : .calls("pin", "memory.pin", ["id": id])
        var key: [String: JSONValue] = ["actions": .array([(record.hasEnded()
            ? PageKeyAction.calls("takeback", "memory.rewrite", ["id": id, "restore": .bool(true)]) : pin).json])]
        if MemoryLifecycle.isRecallEligible(record.lifecycle) { key["open"] = .string(MemoriesFaceTarget.memory(record.id).link) }
        return .object(key)
    }

    nonisolated static func forgetLever(_ id: String) -> PartFace.Action {
        .init(id: "forget", label: "Forget this…", role: .destructive, call: PartFace.Call("memory.forget", ["id": .string(id)]))
    }

    nonisolated static func reviewLevers(_ id: String) -> [PartFace.Action] {
        let review = { (decision: String) in PartFace.Call("memory.review", ["id": .string(id), "decision": .string(decision)]) }
        return [.init(id: "accept", label: "Keep", role: .primary, call: review("accept")),
                .init(id: "reject", label: "Don't keep", role: .destructive, call: review("reject"))]
    }

    nonisolated static func memoryFact(_ choice: PresentationMemory) -> JSONValue {
        .object(["id": .string(MemoriesFaceTarget.memory(choice.id).row), "title": .string(choice.title), "detail": .string(choice.detail)])
    }

    nonisolated static func memoryFact(waiting proposal: ProposalRecord) -> JSONValue {
        .object(["id": .string(proposal.id), "content": .string(proposal.wording), "createdAt": .string(proposal.createdAt),
                 "kind": faceText(proposal.metadata?.objectValue?["kind"]?.stringValue),
                 "close": faceText(proposal.metadata?.objectValue?[MemoryStorage.closeRejectionKey]?.stringValue)])
    }

    nonisolated static func memoryFact(rejected proposal: ProposalRecord) -> JSONValue {
        .object(["id": .string(proposal.id), "content": .string(proposal.wording), "createdAt": .string(proposal.createdAt)])
    }

    func memoriesFact(_ record: MindCore.MemoryRecord, trust: PeerDataTaint.TrustRead, person: String?, now: Date) -> JSONValue {
        let ordered = KeptMemories.time(of: record)
        return .object([
            "id": .string(record.id), "text": .string(record.wording), "pinned": .bool(record.pinned == true),
            "lifecycle": .string(MemoryLifecycle.normalized(record.lifecycle)),
            "orderSeconds": ordered.map { JSONValue.double($0.timeIntervalSince1970) } ?? .null,
            "when": .string(KeptMemories.Span(of: ordered, now: now).rawValue),
            "ended": faceText(record.hasEnded(at: now) ? record.validTo.flatMap(UserDisplayFormatters.parseISOTimestamp)
                .map { Self.dayWords($0, now: now) ?? "today" } : nil),
            "source": faceText(record.sourceRunId),
            "warning": faceText(MemorySenseProvenance.warning(in: record.extras)),
            "from": .array(MemoryDataProvenance.sources(in: record.extras, trust: trust).map(JSONValue.string)),
            "roots": .array((MemoryDataProvenance.rootsJSON(record.extras, trust: trust).arrayValue ?? []).map { root in
                Self.toldFact(root.objectValue ?? [:], person: person, now: now)
            }),
        ])
    }

    private nonisolated static func dayWords(_ date: Date, now: Date) -> String? {
        let calendar = Calendar.current
        guard !calendar.isDate(date, inSameDayAs: now) else { return nil }
        let words = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? words : words.year())
    }

    private nonisolated static func toldFact(_ root: [String: JSONValue], person: String?, now: Date) -> JSONValue {
        let by = root["by"]?.stringValue, date = root["at"]?.stringValue.flatMap(UserDisplayFormatters.parseISOTimestamp)
        let day = date.flatMap { dayWords($0, now: now) }
        let attested = root["person"]?.boolValue == true && by != nil
            && [person?.lowercased(), MemoryDataProvenance.unnamedPerson].contains(by?.lowercased())
        return .object(["how": root["how"] ?? .null, "by": faceText(by), "day": faceText(day), "you": .bool(attested)])
    }

    static var memoryPageKeys: [String: JSONValue] {
        [
            "search-field": .object(["set": .object(PartFace.Call("memories.search").input)]),
            "graph": .object(["open": .string(MemoriesFaceTarget.graph.link)]),
            "upkeep": .object(["open": .string(MemoriesFaceTarget.upkeep.link)]),
            "refresh": .object(["actions": .array([PageKeyAction.calls("refresh", "memories.refresh").json])]),
        ]
    }

    func memoryPageFacts(_ input: [String: JSONValue]) -> JSONValue {
        var found = Set<String>()
        var facts = input.mapValues { value in
            value.mapStrings { text in
                let safe = ContextSecretContentPolicy.redactedFragment(text)
                for version in [safe, TodayWords.plain(safe)] {
                    for character in version where String(character).utf16.count > 1 { found.insert(String(character)) }
                }
                return safe
            }
        }
        let clusters = found.sorted { $0.utf16.count != $1.utf16.count ? $0.utf16.count > $1.utf16.count : $0 < $1 }
        facts["clusters"] = .array(clusters.map(JSONValue.string))
        return .object(facts)
    }

    @MainActor func memoriesSearch(_ input: [String: JSONValue], surface: String?) throws -> HostVerbEffect {
        guard case .string(let raw)? = input["value"] else {
            throw PartCallError(code: "invalid_value", message: "Search takes value: the words to search for, or empty; nothing was searched.")
        }
        let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.isEmpty || words.count >= 3 else {
            throw PartCallError(code: "short_query", message: "Search needs at least three letters; nothing was searched.")
        }
        return { [self] in
            let reading = await memory.search(query: words, surface: surface)
            if let issue = reading.issue { throw PartCallError(code: "memory_search_unavailable", message: issue) }
            return words.isEmpty ? "Memories shows every memory." : "Memories searched for \u{201C}\(words)\u{201D}."
        }
    }

    @MainActor func memoriesBringBack(_ input: [String: JSONValue]) async throws -> HostVerbEffect {
        guard let raw = input["from"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            throw PartCallError(code: "invalid_from", message: """
                Bring back takes from: an archive .zip, an old data folder, or its memory/memory.sqlite; nothing was brought back.
                """)
        }
        let from = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
        let root = dataRoot
        let owner = MemoryStore.resolvedOwner(dataRoot: root)
        let prepared = try await MemoryBringBack.prepare(from: from, into: root)
        guard !prepared.memories.isEmpty || prepared.toRename > 0 else {
            throw PartCallError(code: "nothing_to_bring", message: prepared.words + " Nothing was brought back.")
        }
        return { [self] in
            let outcome = await MemoryBringBack.run(prepared, into: root, owner: owner)
            _ = try? await memoriesRefresh()
            return prepared.words + " " + outcome.words
        }
    }

    @MainActor func memoriesRefresh() async throws -> String {
        let kept = try await keptMemories(surface: nil, now: Date()).total
        return "Read \(kept) kept \(kept == 1 ? "memory" : "memories") again."
    }
}
