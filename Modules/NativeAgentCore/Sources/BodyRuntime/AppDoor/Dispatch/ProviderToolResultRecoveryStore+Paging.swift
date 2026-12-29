import MacNerves
import MindCore
import DeskCore
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ProviderToolResultRecoveryStore+Paging.swift` | Checked paging, search, selection and continuation with a receipt lookup for unavailable output |

extension ProviderToolResultRecoveryStore {
    package func page(
        handle: String,
        page: Int,
        dataRoot: URL,
        turn: Turn,
        query: String? = nil,
        pages: Int = 1,
        wholeIfAvailable: Bool = false,
        includeTextPreviews: Bool = false,
        overview: (receipts: [JSONValue], actions: [JSONValue])? = nil,
        providerReply: (@Sendable ([String: JSONValue]) -> [String: JSONValue])? = nil
    ) -> JSONValue {
        switch retained(handle: handle, dataRoot: dataRoot, turn: turn) {
        case .failure(let refusal): return refusal
        case .loaded(let key, var entry):
            if wholeIfAvailable, let value = entry.whole {
                return .object(["status": .string("completed"), "recovery_only": .bool(true), "result_handle": .string(entry.handle), "value": value])
            }
            defer { if let index = entries.firstIndex(where: { $0.url == key }) { entries[index].entry = entry } }
            do {
                return try render(&entry, page: page, turn: turn, query: query, pages: pages, includeTextPreviews: includeTextPreviews,
                    overview: overview, providerReply: providerReply)
            } catch {
                return unavailable(handle: handle, reason: "result_spill_unreadable", cause: handle == entry.handle ? error.localizedDescription : "")
            }
        }
    }

    func observation(_ held: ScriptObservations.Observation, turn: Turn, paths: [String]? = nil,
                     page: Int = 0, query: String? = nil, pages: Int = 1) -> JSONValue {
        do {
            let content = Data(try held.value.serialize(pretty: false).utf8)
            let tool = ToolNameAliases.ranTool("app", input: held.source.objectValue ?? [:])
            var entry = Entry(handle: held.name, toolName: tool, content: content, parsed: held.value, paths: nil,
                              conversations: [], omittedBytes: 0, originalBytes: content.count, resultClass: .succeeded,
                              sectionBudget: ToolResultSections.pageBudget, source: continuation(held.value, toolName: tool))
            if let paths { return selected(entry, paths: paths, turn: turn) }
            return try render(&entry, page: page, turn: turn, query: query, pages: pages)
        } catch {
            return .object(["status": .string("failed"), "reason": .string("observation_page_unavailable"), "effects": .string("none")])
        }
    }

    private func render(_ entry: inout Entry, page: Int, turn: Turn, query: String?, pages: Int, includeTextPreviews: Bool = false,
                        overview: (receipts: [JSONValue], actions: [JSONValue])? = nil,
                        providerReply: (@Sendable ([String: JSONValue]) -> [String: JSONValue])? = nil) throws -> JSONValue {
        let layout = try entry.layout ?? pageLayout(entry)
        entry.layout = layout
        let handle = entry.handle
        let asked = page
        var page = page
        var batch: [String: JSONValue] = [:]
        var result = readPage(&entry, layout: layout, page: page, query: query)
        if let overview, result.objectValue?["sections"] != nil {
            batch["steps"] = Self.batchOverview(receipts: overview.receipts, actions: overview.actions, sections: layout.sectionProjection)
            batch["step_readback"] = .string("To inspect a step, read app result.page with this result_handle and its section_page as page.")
        }
        var queryPages: JSONValue?
        if page > 0, let query, query.contains(where: { !$0.isWhitespace }), result.objectValue?["reason"] == .string("page_out_of_range") {
            queryPages = result.objectValue?["page_count"]
            page = 0
            result = readPage(&entry, layout: layout, page: 0, query: query)
        }
        func restarted(_ answer: [String: JSONValue]) -> [String: JSONValue] {
            guard let queryPages else { return answer }
            var object = answer
            object["page_asked"] = .int(Int64(asked))
            object["page_count"] = queryPages
            object["page_note"] = .string("""
                Page \(asked) is past the end of this query's \(queryPages.scalarText ?? "") pages, so this is its page 0. A page number belongs \
                to one query; follow next_call from here.
                """)
            return object
        }
        func bytes(_ value: JSONValue?) -> Int { (try? (value ?? .null).serialize(pretty: false).utf8.count) ?? .max }
        let textPreviews = includeTextPreviews ? layout.textPreviews : []
        let previewBytes = textPreviews.isEmpty ? 0 : bytes(.object(["text_previews": .array(textPreviews)]))
        func call(at page: Int) -> JSONValue {
            var args: [String: JSONValue] = ["result_handle": .string(handle), "page": .int(Int64(page))]
            if let query { if !query.isEmpty { args["query"] = .string(query) } } else { args["raw"] = .bool(true) }
            if query == nil || pages < Self.usualSectionPages { args["pages"] = .int(Int64(pages)) }
            return .object(["tool": .string("app"), "input": .object(["action": .string("result.page"), "args": .object(args)])])
        }
        func replyFields(_ answer: [String: JSONValue]) -> [String: JSONValue] {
            var object = answer
            if !textPreviews.isEmpty { object["text_previews"] = .array(textPreviews) }
            object.merge(batch) { _, field in field }
            object["full_result_retained"] = .bool(entry.omittedBytes == 0)
            object["omitted_bytes"] = .int(Int64(entry.omittedBytes))
            object["version"] = entry.version
            object[WhoseWords.key] = entry.whose
            object = restarted(object)
            let next = object["next_page"]?.integerValue.flatMap(Int.init(exactly:))
            if next != nil { object["query"] = nil }
            if case .string(let detail)? = object["detail"] {
                object["detail"] = .string(detail + (next == nil ? " Last page." : " Follow next_call."))
            }
            object["next_call"] = next.map { call(at: $0) } ?? .null
            return object
        }
        let room: (whole: Int, share: Int)? = turn.reach.isCode ? (turn.reach.room, turn.reach.room) : turn[AnswerRoomPart.self]?.allowance
        if let room, ToolResult(result).said("completed"), bytes(result) + previewBytes + bytes(entry.version) + 1_000 > room.whole {
            let read = result.objectValue ?? [:]
            return .object(restarted(["status": .string("completed"), "result_handle": .string(handle), "page": .int(Int64(page)),
                "page_count": read["page_count"] ?? .null,
                "raw_page_count": .int(Int64(max(1, layout.pageByteOffsets.count - 1))),
                "original_bytes": .int(Int64(entry.originalBytes)),
                "pages_read": .int(0), "next_page": .int(Int64(page)), "has_more": .bool(true), "reading_complete": .bool(false),
                "recovery_only": .bool(true),
                "detail": .string("This answer is full, so this page was not read. Read it with next_call."),
                "next_call": call(at: page)]))
        }
        if pages > 1, case .object(var answer) = result, ToolResult(result).said("completed") {
            let body = query == nil ? "content" : (answer["matches"] == nil ? "sections" : "matches")
            let budget = (room?.share ?? ProviderToolResultPage.defaultMaxUTF8Bytes) - previewBytes - 1_000
                - max(0, bytes(result) - bytes(answer[body]))
            let origin = answer["offset"]
            func joinedAnswer(_ lastPage: [String: JSONValue], read: Int) -> [String: JSONValue] {
                var joined = lastPage
                joined["pages_read"] = .int(Int64(read))
                joined["offset"] = origin
                joined["page"] = .int(Int64(page))
                return joined
            }
            var used = bytes(answer[body]), read = 1
            while read < pages, case .int(let next)? = answer["next_page"] {
                let more = readPage(&entry, layout: layout, page: Int(next), query: query)
                guard case .object(var joined) = more, ToolResult(more).said("completed") else { return more }
                let added = bytes(joined[body])
                if providerReply == nil || room != nil {
                    guard added <= budget - used else { break }
                }
                if case .string(let head)? = answer[body], case .string(let tail)? = joined[body] { joined[body] = .string(head + tail) }
                if case .array(let head)? = answer[body], case .array(let tail)? = joined[body] { joined[body] = .array(head + tail) }
                for count in ["page_bytes", "displayed_sections", "displayed_matches"] {
                    if case .int(let head)? = answer[count], case .int(let tail)? = joined[count] { joined[count] = .int(head + tail) }
                }
                if let providerReply {
                    let candidate = providerReply(replyFields(joinedAnswer(joined, read: read + 1)))
                    guard let size = try? JSONValue.object(candidate).receiptText().utf8.count, size <= ProviderToolResultPage.defaultMaxUTF8Bytes else { break }
                }
                answer = joined
                used += added
                read += 1
            }
            if read > 1 || providerReply == nil { result = .object(joinedAnswer(answer, read: read)) }
        }
        let reply = ToolResult(result)
        if case .object(let answer) = result, reply.said("completed"), reply.status == answer["status"]?.stringValue {
            result = .object(replyFields(answer))
        }
        return result
    }

    private func unavailable(handle: String, reason: String, cause: String = "") -> JSONValue {
        let receipt = handle.hasPrefix("receipt-") ? UUID(uuidString: String(handle.dropFirst(8).prefix(36))) : nil
        var args: [String: JSONValue] = [:]
        if let receipt {
            args["receipt_id"] = .string(receipt.uuidString.lowercased())
            args["fields"] = .array(["receipt", "result_recovery"].map(JSONValue.string))
        }
        let recovery = receipt == nil
            ? "No receipt ID was found in this handle. next_call lists recent receipts in the allowed scope."
            : "next_call checks for the dispatch receipt by ID."
        return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string(reason),
            "detail": .string("""
                Retained output \(handle) is unavailable. \(cause) \
                \(recovery) \
                Missing output does not establish failure. Never repeat a write to recover output.
                """),
            "remedy": .object(["kind": .string("inspect"),
                "instruction": .string("Check for receipts with next_call. If unavailable, inspect the affected state. Never repeat a write to recover output."),
                "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("trace.receipts"), "args": .object(args)])])])])
    }

    private enum Retained {
        case loaded(URL, Entry)
        case failure(JSONValue)
    }

    func source(_ handle: String, turn: Turn) -> (body: JSONValue, paths: [ResultReading.Path], raw: Data)? {
        guard case .loaded(_, let entry) = retained(handle: handle, dataRoot: turn.dataRoot, turn: turn),
              let body = entry.whole, let paths = entry.paths else { return nil }
        return (body, paths, entry.content)
    }

    func comparison(_ handle: String, turn: Turn) -> [JSONValue]? {
        guard !turn.untrustedSteering, validHandle(handle),
              case .loaded(_, let entry) = retained(handle: handle, dataRoot: turn.dataRoot, turn: turn),
              entry.toolName == "ability.save" else { return nil }
        return entry.whole?.objectValue?["cases"]?.arrayValue
    }

    func whole(_ handle: String, dataRoot: URL, turn: Turn) -> JSONValue? {
        guard case .loaded(_, let entry) = retained(handle: handle, dataRoot: dataRoot, turn: turn) else { return nil }
        return entry.whole
    }

    private func retained(handle: String, dataRoot: URL, turn: Turn) -> Retained {
        if validHandle(handle) {
            if let result = exact(handle, dataRoot: dataRoot, turn: turn) { return result }
            return .failure(.object(["status": .string("refused"), "effects": .string("none"), "reason": .string("result_not_in_conversation"),
                "detail": .string("A turn steered by an untrusted source reads only results produced in its own conversation. No body was disclosed.")]))
        }
        guard handle.hasPrefix("receipt-"), let id = UUID(uuidString: String(handle.dropFirst(8))) else {
            return .failure(unavailable(handle: handle, reason: "result_handle_unavailable"))
        }
        let prefix = "receipt-" + id.uuidString.lowercased() + "."
        let root = dataRoot.standardizedFileURL.appendingPathComponent("tool_results")
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: root.path) }
        catch {
            let missing = (error as? CocoaError)?.code == .fileReadNoSuchFile
            return .failure(unavailable(handle: handle, reason: missing ? "result_handle_unavailable" : "result_spill_unreadable"))
        }
        var first: Retained?
        var choices: [String] = []
        for name in names where name.hasPrefix(prefix) && validHandle(name) {
            guard let candidate = exact(name, dataRoot: dataRoot, turn: turn) else { continue }
            switch candidate {
            case .loaded:
                if first == nil { first = candidate }
                choices.append(name)
            case .failure:
                return .failure(unavailable(handle: handle, reason: "result_spill_unreadable"))
            }
        }
        guard let first else { return .failure(unavailable(handle: handle, reason: "result_handle_unavailable")) }
        guard choices.count == 1 else {
            return .failure(.object(["status": .string("failed"), "effects": .string("none"), "reason": .string("ambiguous_result_handle"),
                "detail": .string("Choose one result_handle."), "result_handles": .array(choices.sorted().map(JSONValue.string))]))
        }
        return first
    }

    private func exact(_ handle: String, dataRoot: URL, turn: Turn) -> Retained? {
        let key = dataRoot.standardizedFileURL.appendingPathComponent("tool_results/" + handle)
        let currentStamp = SnapshotTailOpLog.fileStamp(key)
        let entry: Entry
        if let hit = entries.first(where: { $0.url == key && $0.stamp == currentStamp }) {
            entry = hit.entry
        } else {
            entries.removeAll { $0.url == key }
            do {
                entry = try loadEntry(handle: handle, url: key)
                if let currentStamp, case .present = currentStamp, currentStamp == SnapshotTailOpLog.fileStamp(key) {
                    cache(entry, at: key, stamp: currentStamp)
                }
            } catch {
                let missing = (error as? CocoaError)?.code == .fileReadNoSuchFile
                return .failure(unavailable(handle: handle, reason: missing ? "result_handle_unavailable" : "result_spill_unreadable",
                    cause: error.localizedDescription))
            }
        }
        guard mayRead(conversations: entry.conversations, turn: turn) else {
            return nil
        }
        return .loaded(key, entry)
    }

    private func readPage(_ entry: inout Entry, layout: Layout, page: Int, query: String?) -> JSONValue {
        let handle = entry.handle
        let offsets = layout.pageByteOffsets
        func located(_ value: JSONValue) -> JSONValue {
            guard case .object(var row) = value,
                  case .int(let start)? = row["raw_byte_start"],
                  case .int(let end)? = row["raw_byte_end"] else { return value }
            row["raw_first_page"] = .int(Int64(offsets.lastIndex(where: { $0 <= start }) ?? 0))
            row["raw_last_page"] = .int(Int64(offsets.lastIndex(where: { $0 < end }) ?? 0))
            return .object(row)
        }
        if let query, query.contains(where: { !$0.isWhitespace }) {
            var search = entry.search?.query == query ? entry.search! : ToolResultSections.Search(query: query, budget: entry.sectionBudget)
            entry.search = nil
            search.fill(through: page, layout.sectionProjection)
            entry.search = search
            guard search.pages.indices.contains(page) else {
                return .object(["status": .string("failed"), "reason": .string("page_out_of_range"),
                    "page_count": .int(Int64(search.pages.count)),
                    "recovery_hint": .string("""
                        Read the same retained result with a page from 0 through \(search.pages.count - 1), keeping query and raw unchanged; do \
                        not rerun the original operation.
                        """)])
            }
            let raw = max(1, offsets.count - 1)
            let matches = search.pages[page].map(located)
            var answer: [String: JSONValue] = [
                "status": .string("completed"),
                "original_result_class": .string(entry.resultClass.rawValue),
                "recovery_only": .bool(true),
                "verification_scope": .string("retained_tool_response_not_external_outcome"),
                "result_handle": .string(handle), "query": .string(query),
                "query_read_as": .string(search.reading.rawValue),
                "page": .int(Int64(page)),
                "offset": .int(Int64(search.pages[..<page].reduce(0) { $0 + $1.count })),
                "matches": .array(matches),
                "displayed_matches": .int(Int64(matches.count)),
                "searched_sections": .int(Int64(search.searched)),
                "section_count": .int(Int64(layout.sectionProjection.count)),
                "has_more": .bool(page + 1 < search.pages.count),
                "next_page": page + 1 < search.pages.count ? .int(Int64(page + 1)) : .null,
                "raw_page_count": .int(Int64(raw)),
                "detail": .string("One hit per retained line or value. Section and line start at 1. Offset and length count Unicode scalars. Read section_page without query."),
            ]
            answer["source_continues"] = entry.source
            return .object(answer)
        }
        if let query {
            let counts = layout.sectionStarts, pageCount = counts.count - 1
            guard page >= 0, page < pageCount else {
                return .object(["status": .string("failed"), "reason": .string("page_out_of_range"),
                    "page_count": .int(Int64(pageCount)),
                    "recovery_hint": .string("""
                        Read the same retained result with a page from 0 through \(pageCount - 1), keeping query and raw unchanged; do not rerun \
                        the original operation.
                        """)])
            }
            let matching = layout.sectionProjection.count, remaining = matching - counts[page + 1]
            let sections = layout.sectionProjection[counts[page]..<counts[page + 1]].map { located($0.value) }
            var answer: [String: JSONValue] = [
                "status": .string("completed"),
                "original_result_class": .string(entry.resultClass.rawValue),
                "recovery_only": .bool(true),
                "verification_scope": .string("retained_tool_response_not_external_outcome"),
                "result_handle": .string(handle), "query": .string(query),
                "page": .int(Int64(page)), "page_count": .int(Int64(pageCount)), "offset": .int(Int64(counts[page])),
                "sections": .array(sections),
                "searched_sections": .int(Int64(layout.sectionProjection.count)),
                "matching_sections": .int(Int64(matching)),
                "displayed_sections": .int(Int64(sections.count)),
                "remaining_sections": .int(Int64(remaining)),
                "has_more": .bool(page + 1 < pageCount),
                "next_page": page + 1 < pageCount ? .int(Int64(page + 1)) : .null,
                "raw_page_count": .int(Int64(max(1, offsets.count - 1))),
                "detail": .string("Positions refer to the retained answer only. raw:true reads its bytes from page 0."),
            ]
            answer["source_continues"] = entry.source
            return .object(answer)
        }
        let pageCount = max(1, offsets.count - 1)
        guard page >= 0, page < pageCount else {
            return .object([
                "status": .string("failed"),
                "reason": .string("page_out_of_range"),
                "page_count": .int(Int64(pageCount)),
                "recovery_hint": .string("Read the same retained result with a page from 0 through \(pageCount - 1); do not rerun the original operation."),
            ])
        }
        let startByte = offsets[page]
        let endByte = offsets[page + 1]
        guard let content = String(data: entry.content[startByte..<endByte], encoding: .utf8) else {
            return unavailable(handle: handle, reason: "result_spill_incomplete")
        }
        let hasMore = page + 1 < pageCount
        let nextPage: JSONValue = hasMore ? .int(Int64(page + 1)) : .null
        var answer: [String: JSONValue] = [
            "status": .string("completed"),
            "original_result_class": .string(entry.resultClass.rawValue),
            "recovery_only": .bool(true),
            "verification_scope": .string("retained_tool_response_not_external_outcome"),
            "tool": .string(entry.toolName),
            "result_handle": .string(handle),
            "page": .int(Int64(page)),
            "page_count": .int(Int64(pageCount)),
            "offset": .int(Int64(startByte)), "unit": .string("bytes"),
            "page_bytes": .int(Int64(endByte - startByte)),
            "original_characters": .int(Int64(layout.characters)),
            "original_bytes": .int(Int64(entry.originalBytes)),
            "content": .string(content),
            "has_more": .bool(hasMore),
            "next_page": nextPage,
        ]
        answer["source_continues"] = entry.source
        return .object(answer)
    }

    package func selected(handle: String, paths: [String], dataRoot: URL, turn: Turn) -> JSONValue {
        switch retained(handle: handle, dataRoot: dataRoot, turn: turn) {
        case .failure(let refusal): return refusal
        case .loaded(_, let entry): return selected(entry, paths: paths, turn: turn)
        }
    }

    private func selected(_ entry: Entry, paths: [String], turn: Turn) -> JSONValue {
        let handle = entry.handle
        func failed(_ reason: String, _ hint: String) -> JSONValue {
            .object(["status": .string("failed"), "effects": .string("none"), "reason": .string(reason), "result_handle": .string(handle),
                     "recovery_hint": .string(hint)])
        }
        guard let whole = entry.whole else {
            return failed("select_needs_whole_json", "This retained result is not one whole JSON value; read it by page or with query.")
        }
        let answer = ToolResult.stepAnswer(whole)
        var kept: JSONValue = .null, missing: [JSONValue] = []
        for path in paths {
            let segments = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)[...]
            if let part = Self.pick(whole, segments) ?? Self.pick(answer, segments) {
                kept = Self.merged(kept, part)
            } else {
                missing.append(.object(["path": .string(path), "there": .array(Self.keysWhereLost(whole, segments).map(JSONValue.string))]))
            }
        }
        var reply: [String: JSONValue] = ["status": .string("completed"), "recovery_only": .bool(true),
            "verification_scope": .string("retained_tool_response_not_external_outcome"), "tool": .string(entry.toolName),
            "original_result_class": .string(entry.resultClass.rawValue), "result_handle": .string(handle),
            "original_bytes": .int(Int64(entry.originalBytes)), "selected": kept]
        if !missing.isEmpty { reply["select_missing"] = .array(missing) }
        reply["source_continues"] = entry.source
        reply[WhoseWords.key] = entry.whose
        reply["selected_bytes"] = .int(Int64((try? kept.serialize(pretty: false).utf8.count) ?? 0))
        let size = (try? JSONValue.object(reply).serialize(pretty: false).utf8.count) ?? .max
        let room = turn.reach.isCode ? turn.reach.room : turn[AnswerRoomPart.self]?.allowance.whole ?? ProviderToolResultPage.defaultMaxUTF8Bytes - 2_000
        guard size <= room else {
            return failed("selection_too_large", "The selected fields are \(size) bytes and \(max(0, room)) fit here. Name fewer or deeper paths, or read by page.")
        }
        return .object(reply)
    }

    static func pick(_ value: JSONValue, _ path: ArraySlice<String>) -> JSONValue? {
        guard let key = path.first else { return value }
        switch value {
        case .object(let fields):
            func carried(_ name: String, _ part: JSONValue, leaf: Bool) -> JSONValue {
                var kept = AppToolExecutor.doorCarried(fields, for: name, leaf: leaf)
                kept[name] = part
                return .object(kept)
            }
            if let child = fields[key] { return pick(child, path.dropFirst()).map { carried(key, $0, leaf: path.count == 1) } }
            if key.hasSuffix("[]"), fields[String(key.dropLast(2))] != nil { return pick(value, ([String(key.dropLast(2))] + path.dropFirst())[...]) }
            guard Self.isReceipt(fields) else { return nil }
            if key == "result" { return pick(value, path.dropFirst()) }
            return fields["result"].flatMap { $0.objectValue == nil ? nil : pick($0, path) }.map { carried("result", $0, leaf: false) }
        case .array(let items):
            if let index = Int(key) { return items.indices.contains(index) ? pick(items[index], path.dropFirst()).map { .object([String(index): $0]) } : nil }
            let rows = items.map { pick($0, path) }
            return rows.contains { $0 != nil } ? .array(rows.map { $0 ?? .null }) : nil
        default: return nil
        }
    }

    static func isReceipt(_ fields: [String: JSONValue]) -> Bool {
        fields["action"] != nil && (fields["status"] != nil || fields["result"] != nil)
    }

    static func keysWhereLost(_ value: JSONValue, _ path: ArraySlice<String>) -> [String] {
        guard let key = path.first else { return [] }
        switch value {
        case .object(let fields):
            if let child = fields[key] { return keysWhereLost(child, path.dropFirst()) }
            if key == "result", Self.isReceipt(fields) { return keysWhereLost(value, path.dropFirst()) }
            if case .object(let inner)? = fields["result"], Self.isReceipt(fields) {
                return inner[key] != nil ? keysWhereLost(.object(inner), path) : Array(inner.keys.sorted().prefix(30))
            }
            return Array(fields.keys.sorted().prefix(30))
        case .array(let items):
            if let index = Int(key) { return items.indices.contains(index) ? keysWhereLost(items[index], path.dropFirst()) : ["list of \(items.count)"] }
            return items.first.map { keysWhereLost($0, path) } ?? ["empty list"]
        default: return []
        }
    }

    static func merged(_ one: JSONValue, _ other: JSONValue) -> JSONValue {
        switch (one, other) {
        case (.object(let a), .object(let b)):
            var both = a.merging(b) { merged($0, $1) }
            if a["partial"] == .bool(true) || b["partial"] == .bool(true) { both["partial"] = .bool(true) }
            return .object(both)
        case (.array(let a), .array(let b)) where a.count == b.count: return .array(zip(a, b).map { merged($0, $1) })
        case (.array(let rows), .object(let byNumber)), (.object(let byNumber), .array(let rows)):
            return .array(rows.enumerated().map { index, row in byNumber[String(index)].map { merged(row, $0) } ?? row })
        case (.null, _): return other
        default: return one
        }
    }
}
