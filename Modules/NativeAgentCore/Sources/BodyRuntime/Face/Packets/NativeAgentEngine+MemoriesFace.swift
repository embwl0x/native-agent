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
        var keys: [String: JSONValue] = [:]
        var memoryLevers: [String: PartFace.Row] = [:]
        var memoryOrder: [String] = []
        var proposalLevers: [PartFace.Row] = []
        var kept: [MindCore.MemoryRecord]?
        do { kept = try await memory.refreshMemories().filter { permitsMemory($0, surface: surface) } }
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
        func memories(_ records: [MindCore.MemoryRecord]) -> JSONValue {
            .array(records.map { record -> JSONValue in
                let id = PartFace.Value.string(record.id)
                let pin: PageKeyAction = record.pinned == true ? .calls("unpin", "memory.rewrite", ["id": id, "pinned": .bool(false)])
                    : .calls("pin", "memory.pin", ["id": id])
                keys["memory:" + record.id] = .object(["open": .string(MemoriesFaceTarget.memory(record.id).link),
                    "actions": .array([pin.json])])
                if memoryLevers[record.id] == nil {
                    memoryOrder.append(record.id)
                    let excerpt = TodayWords.line(ContextSecretContentPolicy.redactedFragment(record.text), limit: 96)
                    memoryLevers[record.id] = .init(id: "memory:" + record.id, title: excerpt.isEmpty ? "An empty note" : excerpt,
                        actions: [.init(id: "forget", label: "Forget this…", role: .destructive, call: PartFace.Call("memory.forget", ["id": id]))])
                }
                return memoriesFact(record, trust: trust, now: now)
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
                            actions: [.init(id: "forget", label: "Forget this…", role: .destructive,
                                           call: PartFace.Call("memory.forget", ["id": .string(choice.id)]))])
                        return .object(["id": .string(row.row), "title": .string(choice.title), "detail": .string(choice.detail)])
                    })])
            } catch is CancellationError { throw CancellationError() }
            catch { facts["hands"] = unavailable(error.localizedDescription) }
        }
        if let kept { facts["kept"] = .object(["state": .string("available"), "memories": memories(kept)]) }
        do {
            let waiting = try await memory.proposals(status: "pending").filter { permitsProposal($0, surface: surface) }
            facts["waiting"] = .object(["state": .string("available"), "proposals": .array(waiting.map { proposal -> JSONValue in
                let review = { (decision: String) in PartFace.Call("memory.review", ["id": .string(proposal.id), "decision": .string(decision)]) }
                let title = ContextSecretContentPolicy.redactedFragment(proposal.content)
                proposalLevers.append(.init(id: "proposal:" + proposal.id, title: title,
                    at: ContextSecretContentPolicy.redactedFragment(proposal.createdAt), tone: .attention,
                    actions: [.init(id: "accept", label: "Keep", role: .primary, call: review("accept")),
                              .init(id: "reject", label: "Don't keep", role: .destructive, call: review("reject"))]))
                return .object(["id": .string(proposal.id), "content": .string(proposal.content), "createdAt": .string(proposal.createdAt),
                    "kind": faceText(proposal.metadata?.objectValue?["kind"]?.stringValue)])
            })])
        }
        catch is CancellationError { throw CancellationError() }
        catch { facts["waiting"] = unavailable(error.localizedDescription) }
        await memory.refreshRejectedHistory()
        let statusFailures = await memory.refreshStatuses()
        try Task.checkCancellation()

        facts["query"] = faceText(query.flatMap { $0.isEmpty ? nil : $0 })
        keys["search-field"] = .object(["set": .object(PartFace.Call("memories.search").input)])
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
                return .object(["id": .string(proposal.id), "content": .string(proposal.content), "createdAt": .string(proposal.createdAt)])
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
        facts["total"] = await memory.totalCount.map { JSONValue.int(Int64($0)) } ?? .null
        facts["momentSource"] = .string(MemoryMoments.sourcePrefix)
        keys["graph"] = .object(["open": .string(MemoriesFaceTarget.graph.link)])
        keys["upkeep"] = .object(["open": .string(MemoriesFaceTarget.upkeep.link)])
        keys["refresh"] = .object(["actions": .array([PageKeyAction.calls("refresh", "memories.refresh").json])])
        facts["keys"] = .object(keys)
        var texts: [String] = []
        facts = facts.mapValues { value in
            value.mapStrings { text in
                let safe = ContextSecretContentPolicy.redactedFragment(text)
                texts.append(safe)
                return safe
            }
        }
        facts["clusters"] = .array(memoriesClusters(texts).map(JSONValue.string))
        let keyLevers = [PartFace.Section(id: "waiting", title: "Waiting for you", style: .list, rows: proposalLevers),
                         PartFace.Section(id: "kept", title: "What I've kept", style: .list, rows: memoryOrder.compactMap { memoryLevers[$0] })]
        return PartFaces.Packet(facts: .object(facts), epoch: epoch, keyLevers: keyLevers)
    }

    private func permitsMemory(_ record: MindCore.MemoryRecord, surface: String?) -> Bool {
        guard let surface else { return true }
        return MemoryRecordDisclosurePolicy.classify(record)?.permits(surface: surface, personaID: nil) == true
    }

    private func permitsProposal(_ proposal: ProposalRecord, surface: String?) -> Bool {
        guard let surface else { return true }
        return MemoryRecordDisclosurePolicy.classify(personaID: proposal.personaId, status: "active", lifecycle: nil,
            tags: nil, metadata: proposal.metadata)?.permits(surface: surface, personaID: nil) == true
    }

    private func memoriesFact(_ record: MindCore.MemoryRecord, trust: PeerDataTaint.TrustRead, now: Date) -> JSONValue {
        let updated = record.updatedAt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let stamp = updated.flatMap { $0.isEmpty ? nil : $0 } ?? record.createdAt
        let ordered = record.updatedAt.flatMap { UserDisplayFormatters.parseISOTimestamp($0) } ?? UserDisplayFormatters.parseISOTimestamp(record.createdAt)
        let calendar = Calendar(identifier: .iso8601)
        return .object([
            "id": .string(record.id), "text": .string(record.text), "pinned": .bool(record.pinned == true),
            "lifecycle": .string(MemoryLifecycle.normalized(record.lifecycle)),
            "at": faceText(stamp.isEmpty ? nil : stamp), "atReadable": .bool(UserDisplayFormatters.parseISOTimestamp(stamp) != nil),
            "orderSeconds": ordered.map { JSONValue.double($0.timeIntervalSince1970) } ?? .null,
            "when": ordered.map { date in
                JSONValue.string(calendar.isDate(date, inSameDayAs: now) ? "today"
                    : calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) ? "week" : "earlier")
            } ?? .null,
            "source": faceText(record.sourceRunId),
            "warning": faceText(MemorySenseProvenance.warning(in: record.extras)),
            "from": .array(MemoryDataProvenance.sources(in: record.extras, trust: trust).map(JSONValue.string)),
            "roots": MemoryDataProvenance.rootsJSON(record.extras, trust: trust),
        ])
    }


    private func memoriesClusters(_ texts: [String]) -> [String] {
        var found = Set<String>()
        for text in texts {
            for version in [text, TodayWords.plain(text)] {
                for character in version where String(character).utf16.count > 1 { found.insert(String(character)) }
            }
        }
        return found.sorted { $0.utf16.count != $1.utf16.count ? $0.utf16.count > $1.utf16.count : $0 < $1 }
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
        let kept = try await memory.refreshMemories()
        return "Read \(kept.count) kept \(kept.count == 1 ? "memory" : "memories") again."
    }
}
