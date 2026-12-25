import MindCore
import struct MindCore.MemoryRecord
import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
// Blueprint: | `MemoryCuration.swift` | Checked memory curation and its outcomes |

public struct MemoryCuration: Sendable {
    static func missingMemoryFailure() -> ToolFailureError {
        ToolFailureError("No memory has that id.", effects: .none,
            nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
            code: "memory_not_found", status: .refused,
            instruction: "Choose an existing id from memory.list.", recovery: .inspect)
    }

    let memoryV2: MemoryStore
    let dataRoot: URL

    public init(memoryV2: MemoryStore, dataRoot: URL) {
        self.memoryV2 = memoryV2
        self.dataRoot = dataRoot
    }

    func statedRoots(_ input: [String: JSONValue], tellers: [String]?) throws -> [MemoryRoot.Telling]? {
        let accepted = "roots: [{how: \(MemoryRoot.How.stated.map(\.rawValue).joined(separator: "|")), by?, since?}], at least one"
        switch input["roots"] {
        case nil, .null?: return nil
        case .array(let items)? where !items.isEmpty:
            return try items.enumerated().map { index, item in
                let path = "roots[\(index)]"
                guard case .object(let fields) = item, Set(fields.keys).isSubset(of: ["how", "by", "since"]) else {
                    throw ToolFailureError("\(path) must be an object with how, and by and since if they apply.", argumentPath: path,
                        accepted: accepted, effects: .none, code: "memory_roots_invalid", status: .refused,
                        instruction: "Correct \(path) in memory.rewrite.", recovery: .correctArguments)
                }
                if let tellers { return MemoryRoot.Telling(how: .told, by: tellers[index]) }
                guard let telling = try ToolDispatcher.telling(how: fields["how"], by: fields["by"], since: fields["since"],
                    names: (path + ".how", path + ".by", path + ".since")), telling.how != .kept else {
                    throw ToolFailureError("\(path) needs how.", argumentPath: path + ".how", accepted: accepted, effects: .none,
                        code: "memory_provenance_required", status: .refused, instruction: "Name how you know it in \(path).how.",
                        recovery: .correctArguments)
                }
                return telling
            }
        default:
            throw ToolFailureError("roots must be a nonempty list.", argumentPath: "roots", accepted: accepted, effects: .none,
                code: "memory_roots_invalid", status: .refused, instruction: "Correct roots in memory.rewrite, or omit it.",
                recovery: .correctArguments)
        }
    }

    static func unchangedNote(_ metadata: JSONValue?, restated: Bool, trust: PeerDataTaint.TrustRead) -> String {
        guard restated, case .held(let roots) = MemoryRoot.reading(metadata) else { return "It already reads this way; nothing was written." }
        let doors = Array(Set(roots.flatMap(\.through))).sorted().map { trust.sourceName($0) ?? $0 }
        guard !doors.isEmpty else {
            return "Nothing was written: each root you stated is one this memory already holds, from the same source on the same day."
        }
        return "Nothing was written: roots carried through " + doors.joined(separator: ", ") + " stay as they are whatever a rewrite states, so a "
            + "change of trust can bring their steer back. An already held telling keeps its date and sources."
    }

    func curationInt(_ input: [String: JSONValue], _ key: String) -> Int? {
        switch input[key] {
        case .int(let i)?: return Int(i)
        case .double(let d)?:
            guard d.isFinite, abs(d) < 1e15 else { return nil }
            return Int(d)
        default: return nil
        }
    }

    enum ListSort: String, Sendable, CaseIterable {
        case newestFirst = "newest_first"
        case oldestFirst = "oldest_first"

        static let values = allCases.map(\.rawValue)
    }

    enum ListStatus: String, Sendable, CaseIterable {
        case active, archived

        static let values = allCases.map(\.rawValue)
    }

    static func curationCursor(sort: ListSort, createdAt: String, id: String) -> String {
        "\(sort.rawValue)|\(createdAt)|\(id)"
    }

    static func curationCursorKey(_ raw: String) -> (sort: ListSort, key: (String, String))? {
        let parts = raw.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let sort = ListSort(rawValue: String(parts[0])),
              !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        return (sort, (String(parts[1]), String(parts[2])))
    }

    static func curationRefusal(_ reason: String) -> JSONValue {
        .object(["status": .string("refused"), "reason": .string(reason),
            "execution": .string("not_run"), "effects": .string("none")])
    }

    public func listMemories(input: [String: JSONValue], surface: String, persona: String?, reach: Reach) async throws -> JSONValue {
        if let value = input["after_id"], value != .null {
            guard case .string(let raw) = value, !raw.isEmpty, raw == raw.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return Self.curationRefusal("after_id must be a nonempty current string. Omit after_id to start a fresh page.")
            }
        }
        if let value = input["pinned"], value != .null, value.boolValue == nil {
            return Self.curationRefusal("pinned must be true or false; omit it to list pinned and unpinned memories together.")
        }
        let includeRoots = input["include_roots"]?.boolValue == true
        let offset = max(0, curationInt(input, "offset") ?? 0)
        let limit = reach.rows(curationInt(input, "limit"), usual: 50, most: 100)
        let sorts = ListSort.values.joined(separator: " or ")
        let sortValue = input["sort"] ?? .null
        guard let sort = sortValue == .null ? ListSort.newestFirst
            : sortValue.stringValue.flatMap(ReadOrder.init).map({ $0 == .newest ? ListSort.newestFirst : .oldestFirst }) else {
            return Self.curationRefusal("sort must be \(sorts). Keep the same sort when following next_after_id.")
        }
        let statusValue = input["status"] ?? .null
        guard let status = statusValue == .null ? ListStatus.active : statusValue.stringValue.flatMap(ListStatus.init(rawValue:)) else {
            return Self.curationRefusal("status must be \(ListStatus.values.joined(separator: " or ")).")
        }
        let afterID = input["after_id"]?.trimmedString
        let cursor = afterID.flatMap { Self.curationCursorKey($0) }
        if afterID != nil {
            guard let cursor else {
                return Self.curationRefusal("""
                    after_id is not a memory.list cursor: it lacks a recognized sort direction. Restart memory.list without after_id and with \
                    offset 0, choosing \(sorts) in sort.
                    """)
            }
            guard cursor.sort == sort else {
                return Self.curationRefusal("""
                    after_id was issued with sort \(cursor.sort.rawValue). Retry with that sort, or restart without after_id and with offset 0 \
                    to change direction.
                    """)
            }
        }
        let kind = input["kind"]?.trimmedString
        let pinned = input["pinned"]?.boolValue
        let listing: (records: [MemoryRecord], total: Int, nextOffset: Int)
        do {
            listing = try await MemoryStore.resolvedStorage(dataRoot: dataRoot).curationPage(
                archived: status == .archived, kind: kind, pinned: pinned,
                surface: surface, persona: persona,
                newestFirst: sort == .newestFirst, afterKey: cursor?.key, offset: offset, limit: limit
            )
        } catch {
            return ToolDispatcher.memoryFailure(error)
        }
        let page = listing.records
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, page.map(\.extras))
        var spent = 0
        let rows: [MemoryEntry] = try reach.told(page, spent: &spent) { record in
            var row = MemoryEntry(record, trust: trust, includeRoots: includeRoots)
            row.text = record.text
            row.source = record.sourceRunId
            if record.pinned == true { row.pinned = true }
            if status == .archived {
                let corrected = MemoryLifecycle.normalized(record.lifecycle) == MemoryLifecycle.corrected
                row.memoryStatus = corrected ? MemoryLifecycle.corrected : record.hasEnded() ? "ended" : "archived"
                if record.hasEnded() { row.ended = record.validTo }
                row.replacedBy = record.extras?.objectValue?["superseded_by"]?.stringValue
                row.archivedBecause = record.extras?.objectValue?["correction_reason"]?.stringValue
                row.archivedAt = record.updatedAt
            }
            return row
        }
        let next = listing.nextOffset - (page.count - rows.count)
        var out = MemoryListAnswer(memories: rows, count: rows.count, total: listing.total, hasMore: next < listing.total,
            remaining: max(0, listing.total - next), offset: next - rows.count)
        if next < listing.total { out.nextOffset = next }
        if let last = page.prefix(rows.count).last, next < listing.total {
            let after = Self.curationCursor(sort: sort, createdAt: last.createdAt, id: last.id)
            out.nextAfterId = after
            var args: [String: JSONValue] = [
                "after_id": .string(after), "sort": .string(sort.rawValue), "status": .string(status.rawValue), "limit": .int(Int64(limit)),
            ]
            if includeRoots { args["include_roots"] = .bool(true) }
            args["kind"] = kind.map(JSONValue.string)
            args["pinned"] = pinned.map(JSONValue.bool)
            out.nextCall = DoorCall("memory.list", args)
        }
        return try out.answer(status: "ok")
    }

    func rewriteTarget(input: [String: JSONValue], surface: String, persona: String?, turn: Turn) async throws
        -> (row: MemoryRecord, roots: [MemoryRoot.Telling]?, tellers: [String]?) {
        guard let id = input["id"]?.trimmedString else {
            throw ToolFailureError("memory.rewrite needs a memory id.", argumentPath: "id", accepted: "an id from memory.list",
                effects: .none, nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
                code: "memory_id_required", status: .refused, instruction: "Choose the id to rewrite.", recovery: .correctArguments)
        }
        let text = input["text"]?.trimmedString
        let pinned = input["pinned"]?.boolValue
        let restore = input["restore"]?.boolValue == true
        let hasRoots = input["roots"] != nil && input["roots"] != .null
        let topics = input["context_topics"].flatMap { $0 == .null ? nil : $0 }
        guard text != nil || pinned != nil || restore || hasRoots || topics != nil else {
            throw ToolFailureError("memory.rewrite needs a change.", argumentPath: "text / pinned / restore / roots / context_topics",
                accepted: "text: nonempty string; pinned: true or false; restore: true; roots: [{how, by?, since?}]; context_topics: [string]",
                effects: .none, nextCall: ToolFailureError.call("app", ["find": .string("memory.rewrite")]),
                code: "memory_rewrite_change_required", status: .refused,
                instruction: "Supply text, pinned, restore, roots or context_topics in memory.rewrite.", recovery: .correctArguments)
        }
        let row: MemoryRecord?
        do {
            row = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
                .memory(id: id).map(MemoryRecord.init(stored:))
        } catch let error as CancellationError {
            throw error
        } catch let error as ToolFailureError {
            throw error
        } catch let error as MemoryStorageError {
            throw error.failure
        } catch let error as MemoryV2Error {
            throw error.failure
        } catch {
            throw ToolFailureError("Memory store read failed: \(error.localizedDescription)", effects: .none,
                owner: "memory store", nextCall: ToolFailureError.call("app", ["page": .string("memories")]),
                code: "memory_store_read_failed",
                instruction: "Inspect memory diagnostics and repair the reported read error; this is not an absent record.")
        }
        guard let row else {
            throw Self.missingMemoryFailure()
        }
        guard let disclosure = MemoryRecordDisclosurePolicy.classify(
            personaID: row.personaId, status: MemoryStorage.isRecoverable(row) ? "active" : row.status,
            lifecycle: MemoryStorage.isRecoverable(row) ? nil : row.lifecycle,
            tags: row.tags, metadata: row.extras
        ) else {
            throw ToolFailureError("This memory is not eligible for disclosure.", effects: .none,
                code: "memory_disclosure_unavailable", status: .refused,
                instruction: "Leave this record unchanged; its lifecycle or disclosure metadata excludes it.", recovery: .terminal)
        }
        if !disclosure.permits(surface: surface, personaID: persona) {
            throw ToolFailureError("This memory is not allowed for this conversation's surface or identity.", effects: .none,
                code: "memory_disclosure_denied", status: .refused,
                instruction: "Leave this record unchanged; do not bypass its disclosure policy.", recovery: .terminal)
        }
        if restore, !MemoryStorage.isRecoverable(row), MemoryEnding.broke(in: row.extras) == nil {
            throw ToolFailureError("This memory is not archived, corrected, graduated, ended or broken; there is nothing to restore.", effects: .none,
                nextCall: ToolFailureError.call("app", ["action": .string("memory.list"), "args": .object(["status": .string("archived")])]),
                code: "memory_restore_ineligible", status: .refused,
                instruction: "Choose a recoverable memory from memory.list status archived.", recovery: .inspect)
        }
        if pinned == true, let refusal = UserPicture.pinFailure(kind: row.memoryKind) {
            throw refusal
        }
        let tellers = try PeerDataTaintDispatcher.memoryTellers("rewrite_memory", input: input, surface: surface, turn: turn,
            rewriteChangesText: text.map { $0 != row.text } == true)
        let roots = try statedRoots(input, tellers: tellers)
        if let topics { _ = try MemoryCommitArguments.restatedContextTopics(topics, kind: row.memoryKind) }
        return (row, roots, tellers)
    }

    public func rewriteMemory(turn: Turn, invocation: ChatToolInvocation, input: [String: JSONValue], surface: String,
        persona: String?) async throws -> JSONValue {
        let row: MemoryRecord
        let roots: [MemoryRoot.Telling]?
        let tellers: [String]?
        do { (row, roots, tellers) = try await rewriteTarget(input: input, surface: surface, persona: persona, turn: turn) }
        catch {
            guard case .object(var failure) = ToolDispatcher.memoryFailure(error) else { throw error }
            failure["execution"] = .string("not_run")
            failure["effects"] = .string("none")
            return .object(failure)
        }
        let text = input["text"]?.trimmedString
        let pinned = input["pinned"]?.boolValue
        let restore = input["restore"]?.boolValue == true
        let topics = input["context_topics"].flatMap { $0 == .null ? nil : $0 }
        let scopeOnly = topics != nil && text == nil && pinned == nil && !restore && roots == nil
        let telling = tellers?.first.map { MemoryRoot.Telling(how: .told, by: $0) } ?? MemoryRoot.Telling(how: .noticed)
        let senseReads = scopeOnly ? nil : (invocation.senseRead?.senseReads ?? invocation.senseReads)
        let context = MemoryWriteContext(turn: turn, senseReads: senseReads,
                                         telling: text.map { $0 != row.text } == true ? telling : nil, tellers: tellers)
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, [row.extras], principals: context.through)
        let steer = MemoryDataProvenance.steering(context.through, trust: trust) + MemoryDataProvenance.sources(in: row.extras, trust: trust)
        if !steer.isEmpty, let restating = roots?.firstIndex(where: \.restatesOwnPast) {
            let who = Array(Set(steer)).sorted().joined(separator: ", ")
            return ToolDispatcher.memoryFailure(ToolFailureError("""
                These words came through \(who), so they stay its telling, dated when it told you. How and since when you know your own past is \
                restated only for words no untrusted agent steered, in a turn none started.
                """, argumentPath: "roots[\(restating)]", effects: .none,
                code: "memory_restatement_steered", status: .refused,
                instruction: "Leave this memory as it is, or restate that root as told by \(steer[0]) without since.", recovery: .correctArguments))
        }
        var update: [String: JSONValue] = [:]
        if let text { update["text"] = .string(text) }
        if let pinned { update["pinned"] = .bool(pinned) }
        update["context_topics"] = topics
        if restore {
            update["status"] = .string("active")
            if !MemoryLifecycle.isRecallEligible(row.lifecycle) {
                update["lifecycle"] = .string(MemoryLifecycle.confirmed)
            }
            if text == nil { update["text"] = .string(row.text) }
        }
        let updated: MemoryRecord, changed: Bool
        do {
            (updated, changed) = try await memoryV2.updateMemory(id: row.id, update: .object(update), restating: roots,
                reviewedRestore: restore && text == nil ? row : nil, context: context)
        } catch MemoryV2Error.recordNotFound {
            return ChatToolOutcome.failure(error: ToolFailureError(
                "The memory disappeared before the rewrite.", effects: .none,
                nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
                code: "memory_not_found", instruction: "Read memory.list before choosing another id.", recovery: .inspect))
        } catch {
            return ToolDispatcher.memoryFailure(error)
        }
        let resultTrust = MemoryDataProvenance.reading(dataRoot: dataRoot, [updated.extras])
        var entry = MemoryEntry(updated, trust: resultTrust)
        entry.text = updated.text
        entry.changed = changed
        entry.pinned = updated.pinned == true
        entry.memoryStatus = updated.status ?? "active"
        entry.since = MemoryDataProvenance.firstKnown(updated.extras, trust: resultTrust)
        if topics != nil { entry.contextTopics = JSONValue.trimmedStringArray(updated.extras?.objectValue?["context_topics"]) }
        if !changed { entry.note = Self.unchangedNote(updated.extras, restated: roots != nil, trust: resultTrust) }
        return try entry.answer(status: "ok", ["effects": .string(changed ? "occurred" : "none")])
    }
}
