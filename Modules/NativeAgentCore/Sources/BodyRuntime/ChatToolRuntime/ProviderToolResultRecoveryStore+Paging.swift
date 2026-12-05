import MacNerves
import MindCore
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ProviderToolResultRecoveryStore+Paging.swift` | Checked paging, search, selection and continuation |

extension ProviderToolResultRecoveryStore {
    package func page(
        handle: String,
        page: Int,
        dataRoot: URL,
        turn: Turn,
        query: String? = nil,
        pages: Int = 1,
        textPreviews: [JSONValue],
        overview: (receipts: [JSONValue], actions: [JSONValue])? = nil
    ) -> JSONValue {
        let key = dataRoot.standardizedFileURL.appendingPathComponent("tool_results/" + handle)
        var result = readPage(handle: handle, page: page, dataRoot: dataRoot, turn: turn, query: query)
        func bytes(_ value: JSONValue?) -> Int { (try? (value ?? .null).serialize(pretty: false).utf8.count) ?? .max }
        let previewBytes = textPreviews.isEmpty ? 0 : bytes(.object(["text_previews": .array(textPreviews)]))
        func call(at page: Int) -> JSONValue {
            var args: [String: JSONValue] = ["result_handle": .string(handle), "page": .int(Int64(page))]
            if let query { if !query.isEmpty { args["query"] = .string(query) } } else { args["raw"] = .bool(true) }
            if pages < Self.usualSectionPages { args["pages"] = .int(Int64(pages)) }
            return .object(["tool": .string("app"), "input": .object(["action": .string("result.page"), "args": .object(args)])])
        }
        let room = turn[AnswerRoomPart.self]?.allowance
        if let room, ToolResult(result).said("completed"), bytes(result) + previewBytes + bytes(entries[key]?.version) + 1_000 > room.whole {
            let read = result.objectValue ?? [:]
            return .object(["status": .string("completed"), "result_handle": .string(handle), "page": .int(Int64(page)),
                "page_count": read["page_count"] ?? .null,
                "raw_page_count": .int(Int64(max(1, (entries[key]?.pageByteOffsets.count ?? 2) - 1))),
                "original_bytes": entries[key].map { .int(Int64($0.originalBytes)) } ?? .null,
                "pages_read": .int(0), "next_page": .int(Int64(page)), "has_more": .bool(true), "reading_complete": .bool(false),
                "recovery_only": .bool(true),
                "detail": .string("This answer is full, so this page was not read. Read it with next_call."),
                "next_call": call(at: page)])
        }
        // A read of several pages joins them in order while the whole answer stays within what one answer holds. Each mode's page size
        // differs, so the body is measured, never assumed: that measure alone sets how many pages one answer carries.
        if overview == nil, pages > 1, case .object(var answer) = result, ToolResult(result).said("completed") {
            let body = query.map { ToolResultSections.queryTerms($0).isEmpty ? "sections" : "matches" } ?? "content"
            let budget = (room?.share ?? ProviderToolResultPage.defaultMaxUTF8Bytes) - previewBytes - 1_000
                - max(0, bytes(result) - bytes(answer[body]))
            func int(_ key: String) -> Int { if case .int(let value)? = answer[key] { Int(value) } else { 0 } }
            var used = bytes(answer[body]), read = 1
            while read < pages, case .int(let next)? = answer["next_page"] {
                let more = readPage(handle: handle, page: Int(next), dataRoot: dataRoot, turn: turn, query: query)
                guard case .object(var joined) = more, ToolResult(more).said("completed") else { return more }
                let added = bytes(joined[body])
                guard added <= budget - used else { break }
                used += added
                if case .string(let head)? = answer[body], case .string(let tail)? = joined[body] { joined[body] = .string(head + tail) }
                if case .array(let head)? = answer[body], case .array(let tail)? = joined[body] { joined[body] = .array(head + tail) }
                for count in ["page_bytes", "displayed_sections", "displayed_matches"] {
                    if case .int(let head)? = answer[count], case .int(let tail)? = joined[count] { joined[count] = .int(head + tail) }
                }
                answer = joined
                read += 1
            }
            answer["pages_read"] = .int(Int64(read))
            let last = int("page")
            answer["page"] = .int(Int64(page))
            if body == "sections" {
                let detail = Self.sectionsDetail(first: page, last: last, count: int("page_count"), raw: int("raw_page_count"),
                    displayed: int("displayed_sections"), matching: int("matching_sections"), remaining: int("remaining_sections"))
                answer["detail"] = .string(detail)
            }
            if body == "matches" {
                answer["detail"] = .string(Self.matchesDetail(first: page, last: last, raw: int("raw_page_count"),
                    displayed: int("displayed_matches"), searched: int("searched_sections"), sections: int("section_count"),
                    readAs: answer["query_read_as"]?.stringValue.flatMap { ToolResultSections.Search.Reading(rawValue: $0) } ?? .phrase))
            }
            result = .object(answer)
        }
        let reply = ToolResult(result)
        if case .object(var object) = result, reply.said("completed"), reply.status == object["status"]?.stringValue {
            if !textPreviews.isEmpty { object["text_previews"] = .array(textPreviews) }
            if let overview, let layout = entries[key]?.sectionPages?.pages {
                object["steps"] = Self.batchOverview(receipts: overview.receipts, actions: overview.actions, pages: layout)
                object["step_readback"] = .string("To inspect a step, read app result.page with this result_handle and its section_page as page.")
            }
            let next: Int?
            if case .int(let value)? = object["next_page"] { next = Int(exactly: value) }
            else { next = nil }
            readCursors[turn.id] = ReadCursor(handle: handle, nextPage: next, query: query)
            object["full_result_retained"] = .bool(entries[key]?.omittedBytes == 0)
            object["omitted_bytes"] = entries[key].map { .int(Int64($0.omittedBytes)) }
            object["version"] = entries[key]?.version
            var args: [String: JSONValue] = ["continue": .bool(true), "result_handle": .string(handle)]
            // Continuing already reads as much as fits; only an asked count travels with it.
            if pages < Self.usualSectionPages { args["pages"] = .int(Int64(pages)) }
            object["next_call"] = next.map { room == nil ? .object(["tool": .string("app"), "input": .object([
                "action": .string("result.page"), "args": .object(args)])]) : call(at: $0) } ?? .null
            result = .object(object)
        }
        return result
    }

    /// Continue the exact last read in this turn, preserving its query/mode. A first read names its retained result.
    /// A query or raw given with the continuation is the read wanted: the same read goes on from its position, a different one starts at its page 0.
    /// An empty query is the whole-sections read: after a search it starts that read at page 0.
    package func continueReading(handle: String?, dataRoot: URL, turn: Turn, pages: Int = 1,
                                 query: String? = nil, raw: Bool = false) -> JSONValue {
        if let cursor = readCursors[turn.id], handle == nil || handle == cursor.handle {
            func reading(_ query: String?) -> String? { query.map { ToolResultSections.queryTerms($0).isEmpty ? "" : $0 } }
            let mode = raw ? nil : query ?? cursor.query
            if reading(mode) != reading(cursor.query) {
                return page(handle: cursor.handle, page: 0, dataRoot: dataRoot, turn: turn, query: mode, pages: pages, textPreviews: [])
            }
            guard let next = cursor.nextPage else {
                let check = readPage(handle: cursor.handle, page: 0, dataRoot: dataRoot, turn: turn, query: nil)
                guard ToolResult(check).said("completed") else { return check }
                let key = dataRoot.standardizedFileURL.appendingPathComponent("tool_results/" + cursor.handle)
                var end: [String: JSONValue] = ["status": .string("completed"), "result_handle": .string(cursor.handle),
                    "has_more": .bool(false), "reading_complete": .bool(true),
                    "full_result_retained": .bool(entries[key]?.omittedBytes == 0), "next_call": .null,
                    "recovery_only": .bool(true),
                    "verification_scope": .string("retained_tool_response_not_external_outcome"),
                    "original_result_class": .string(entries[key]?.resultClass.rawValue ?? "unknown"),
                    "detail": .string("You reached the end of this retained result. No operation was repeated.")]
                end["source_continues"] = entries[key]?.source
                return .object(end)
            }
            return page(handle: cursor.handle, page: next, dataRoot: dataRoot, turn: turn, query: cursor.query, pages: pages, textPreviews: [])
        }
        guard let handle else {
            return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string("missing_result_handle"),
                "recovery_hint": .string("Name result_handle for the first read in this turn; subsequent continue reads keep its position.")])
        }
        return page(handle: handle, page: 0, dataRoot: dataRoot, turn: turn, query: raw ? nil : query ?? "", pages: pages, textPreviews: [])
    }

    private func unavailable(handle: String, reason: String, cause: String = "") -> JSONValue {
        let receipt = handle.hasPrefix("receipt-") ? UUID(uuidString: String(handle.dropFirst(8).prefix(36))) : nil
        var args: [String: JSONValue] = ["view": .string("receipts")]
        if let receipt {
            args["receipt_id"] = .string(receipt.uuidString.lowercased())
            args["fields"] = .array(["receipt", "result_recovery"].map(JSONValue.string))
        }
        let recovery = receipt == nil
            ? "This handle has no bound receipt; next_call lists this conversation's receipts."
            : "next_call reads the original dispatch receipt."
        return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string(reason),
            "detail": .string("""
                Retained output \(handle) is unavailable. \(cause) \
                \(recovery) \
                Missing output does not establish failure; never repeat a write to recover output.
                """),
            "remedy": .object(["kind": .string("inspect"),
                "instruction": .string("Read the retained receipt with next_call; missing output never authorizes repeating a write."),
                "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("trace.recent"), "args": .object(args)])])])])
    }

    private static func sectionsDetail(first: Int, last: Int, count: Int, raw: Int, displayed: Int, matching: Int, remaining: Int) -> String {
        let shown = first == last ? "Page \(first) displays" : "Pages \(first) through \(last) display"
        return """
            \(shown) \(displayed) of \(matching) matching sections, of \(count) section pages numbered from 0; \(remaining) sections \
            remain after this. Paths and line numbers identify positions in this retained response only; unread source content was not \
            searched. Continue with next_call. raw=true reads the original response bytes instead, in \(raw) raw pages of their own.
            """
    }

    private static func matchesDetail(first: Int, last: Int, raw: Int, displayed: Int, searched: Int, sections: Int,
                                      readAs: ToolResultSections.Search.Reading) -> String {
        let shown = first == last ? "Page \(first) displays" : "Pages \(first) through \(last) display"
        let rule = readAs == .phrase
            ? "The query was read as the phrase as written, case aside: a match is the first place in a line that holds the phrase"
            : """
                The phrase as written is nowhere in this result, so its words were read separately: a match is the first place in a line \
                that holds one of them, from a section that holds every word
                """
        return """
            \(shown) \(displayed) matches; the search has read \(searched) of \(sections) sections, only as far as these pages, so later \
            matches are found as reading goes on. \(rule); a line gives one match: path; line, numbered from 1 within the string at path; \
            offset, in Unicode scalars from the \
            start of the line or value to where text starts, when text is not the whole line; text, the line or a window of a long line \
            around the match; before and after, the adjacent lines. To read the whole section around a match, read tool_result_page with \
            page set to its section_page and no query. Paths, lines and offsets identify positions in this retained response only; unread \
            source content was not searched. Continue with next_call. raw=true reads the original response bytes instead, in \(raw) raw \
            pages of their own.
            """
    }

    private func readPage(
        handle: String, page: Int, dataRoot: URL, turn: Turn, query: String?
    ) -> JSONValue {
        guard validHandle(handle) else {
            return unavailable(handle: handle, reason: "result_handle_unavailable")
        }
        let key = dataRoot.standardizedFileURL.appendingPathComponent("tool_results/" + handle)
        let currentStamp = SnapshotTailOpLog.fileStamp(key)
        let cacheHit: Bool = if case .present = currentStamp, entries[key] != nil, entryStamps[key] == currentStamp { true } else { false }
        if !cacheHit {
            invalidateCache(at: key)
            do {
                let stampBefore = SnapshotTailOpLog.fileStamp(key)
                let loaded = try loadEntry(handle: handle, url: key)
                let stampAfter = SnapshotTailOpLog.fileStamp(key)
                let certified: SnapshotTailOpLog.FileStamp? = if case .present = stampBefore, stampBefore == stampAfter { stampAfter } else { nil }
                cache(loaded, at: key, stamp: certified)
            } catch {
                let missing = (error as? CocoaError)?.code == .fileReadNoSuchFile
                return unavailable(handle: handle, reason: missing ? "result_handle_unavailable" : "result_spill_unreadable",
                    cause: error.localizedDescription)
            }
        }
        guard var entry = entries[key] else { return unavailable(handle: handle, reason: "result_handle_unavailable") }
        guard mayRead(entry, turn: turn) else {
            return .object(["status": .string("refused"), "effects": .string("none"), "reason": .string("result_not_in_conversation"),
                "detail": .string("A turn steered by an untrusted source reads only results produced in its own conversation. No body was disclosed.")])
        }
        if let query, !ToolResultSections.queryTerms(query).isEmpty {
            var search = entry.search?.query == query ? entry.search! : ToolResultSections.Search(query: query, budget: entry.sectionBudget)
            entry.search = nil
            search.fill(through: page, entry.sectionProjection)
            entry.search = search
            entries[key] = entry
            guard search.pages.indices.contains(page) else {
                return .object(["status": .string("failed"), "reason": .string("page_out_of_range"),
                    "page_count": .int(Int64(search.pages.count)),
                    "recovery_hint": .string("""
                        Read the same retained result with a page from 0 through \(search.pages.count - 1), keeping query and raw unchanged; do \
                        not rerun the original operation.
                        """)])
            }
            let raw = max(1, entry.pageByteOffsets.count - 1)
            let matches = search.pages[page].map { row -> JSONValue in
                guard case .object(var pointer) = row,
                      case .int(let start)? = pointer["raw_byte_start"],
                      case .int(let end)? = pointer["raw_byte_end"] else { return row }
                pointer["raw_first_page"] = .int(Int64(max(0, entry.pageByteOffsets.lastIndex(where: { $0 <= start }) ?? 0)))
                pointer["raw_last_page"] = .int(Int64(max(0, entry.pageByteOffsets.lastIndex(where: { $0 < end }) ?? 0)))
                return .object(pointer)
            }
            var answer: [String: JSONValue] = [
                "status": .string("completed"),
                "original_result_class": .string(entry.resultClass.rawValue),
                "recovery_only": .bool(true),
                "verification_scope": .string("retained_tool_response_not_external_outcome"),
                "result_handle": .string(handle), "query": .string(query),
                "query_read_as": .string(search.reading.rawValue),
                "page": .int(Int64(page)),
                "matches": .array(matches),
                "displayed_matches": .int(Int64(matches.count)),
                "searched_sections": .int(Int64(search.searched)),
                "section_count": .int(Int64(entry.sectionProjection.count)),
                "has_more": .bool(page + 1 < search.pages.count),
                "next_page": page + 1 < search.pages.count ? .int(Int64(page + 1)) : .null,
                "raw_page_count": .int(Int64(raw)),
                "detail": .string(Self.matchesDetail(first: page, last: page, raw: raw, displayed: matches.count,
                    searched: search.searched, sections: entry.sectionProjection.count, readAs: search.reading)),
            ]
            answer["source_continues"] = entry.source
            return .object(answer)
        }
        if let query {
            if entry.sectionPages?.query != query {
                let pages = ToolResultSections.pages(sections: entry.sectionProjection, budget: entry.sectionBudget)
                entry.sectionPages = (query, pages, pages.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.count) })
                entries[key] = entry
            }
            let (_, pages, counts) = entry.sectionPages!
            guard pages.indices.contains(page) else {
                return .object(["status": .string("failed"), "reason": .string("page_out_of_range"),
                    "page_count": .int(Int64(pages.count)),
                    "recovery_hint": .string("""
                        Read the same retained result with a page from 0 through \(pages.count - 1), keeping query and raw unchanged; do not rerun \
                        the original operation.
                        """)])
            }
            let matching = counts[pages.count], remaining = matching - counts[page + 1]
            let sections = pages[page].map { section -> JSONValue in
                guard case .object(var row) = section,
                      case .int(let start)? = row["raw_byte_start"],
                      case .int(let end)? = row["raw_byte_end"] else { return section }
                row["raw_first_page"] = .int(Int64(max(0, entry.pageByteOffsets.lastIndex(where: { $0 <= start }) ?? 0)))
                row["raw_last_page"] = .int(Int64(max(0, entry.pageByteOffsets.lastIndex(where: { $0 < end }) ?? 0)))
                return .object(row)
            }
            var answer: [String: JSONValue] = [
                "status": .string("completed"),
                "original_result_class": .string(entry.resultClass.rawValue),
                "recovery_only": .bool(true),
                "verification_scope": .string("retained_tool_response_not_external_outcome"),
                "result_handle": .string(handle), "query": .string(query),
                "page": .int(Int64(page)), "page_count": .int(Int64(pages.count)),
                "sections": .array(sections),
                "searched_sections": .int(Int64(entry.sectionProjection.count)),
                "matching_sections": .int(Int64(matching)),
                "displayed_sections": .int(Int64(sections.count)),
                "remaining_sections": .int(Int64(remaining)),
                "has_more": .bool(page + 1 < pages.count),
                "next_page": page + 1 < pages.count ? .int(Int64(page + 1)) : .null,
                "raw_page_count": .int(Int64(max(1, entry.pageByteOffsets.count - 1))),
                "detail": .string(Self.sectionsDetail(first: page, last: page, count: pages.count,
                    raw: max(1, entry.pageByteOffsets.count - 1), displayed: sections.count, matching: matching, remaining: remaining)),
            ]
            answer["source_continues"] = entry.source
            return .object(answer)
        }
        let pageCount = max(1, entry.pageByteOffsets.count - 1)
        guard page >= 0, page < pageCount else {
            return .object([
                "status": .string("failed"),
                "reason": .string("page_out_of_range"),
                "page_count": .int(Int64(pageCount)),
                "recovery_hint": .string("Read the same retained result with a page from 0 through \(pageCount - 1); do not rerun the original operation."),
            ])
        }
        let startByte = entry.pageByteOffsets[page]
        let endByte = entry.pageByteOffsets[page + 1]
        let content: String
        guard let text = String(data: entry.content.subdata(in: startByte..<endByte), encoding: .utf8) else {
            return unavailable(handle: handle, reason: "result_spill_incomplete")
        }
        content = text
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
            "page_bytes": .int(Int64(endByte - startByte)),
            "original_characters": .int(Int64(entry.characters)),
            "original_bytes": .int(Int64(entry.originalBytes)),
            "content": .string(content),
            "has_more": .bool(hasMore),
            "next_page": nextPage,
        ]
        answer["source_continues"] = entry.source
        return .object(answer)
    }

    package func selected(handle: String, paths: [String], dataRoot: URL, turn: Turn) -> JSONValue {
        let first = readPage(handle: handle, page: 0, dataRoot: dataRoot, turn: turn, query: nil)
        let key = dataRoot.standardizedFileURL.appendingPathComponent("tool_results/" + handle)
        guard ToolResult(first).said("completed"), let entry = entries[key] else { return first }
        func failed(_ reason: String, _ hint: String) -> JSONValue {
            .object(["status": .string("failed"), "effects": .string("none"), "reason": .string(reason), "result_handle": .string(handle),
                     "recovery_hint": .string(hint)])
        }
        guard entry.omittedBytes == 0, let whole = try? JSONDecoder().decode(JSONValue.self, from: entry.content) else {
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
        reply["selected_bytes"] = .int(Int64((try? kept.serialize(pretty: false).utf8.count) ?? 0))
        let size = (try? JSONValue.object(reply).serialize(pretty: false).utf8.count) ?? .max
        let room = turn[AnswerRoomPart.self]?.allowance.whole ?? ProviderToolResultPage.defaultMaxUTF8Bytes - 2_000
        guard size <= room else {
            return failed("selection_too_large", "The selected fields are \(size) bytes and \(max(0, room)) fit here. Name fewer or deeper paths, or read by page.")
        }
        return .object(reply)
    }

    static func pick(_ value: JSONValue, _ path: ArraySlice<String>) -> JSONValue? {
        guard let key = path.first else { return value }
        switch value {
        case .object(let fields):
            if let child = fields[key] { return pick(child, path.dropFirst()).map { .object([key: $0]) } }
            // A receipt holds its answer flat or under `result`: a path written either way finds it. Any other object is read as written.
            guard Self.isReceipt(fields) else { return nil }
            if key == "result" { return pick(value, path.dropFirst()) }
            return fields["result"].flatMap { $0.objectValue == nil ? nil : pick($0, path) }.map { .object(["result": $0]) }
        case .array(let items):
            // One element taken by number keeps its number, so two such paths never fold into one row.
            if let index = Int(key) { return items.indices.contains(index) ? pick(items[index], path.dropFirst()).map { .object([key: $0]) } : nil }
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
        case (.object(let a), .object(let b)): .object(a.merging(b) { merged($0, $1) })
        case (.array(let a), .array(let b)) where a.count == b.count: .array(zip(a, b).map { merged($0, $1) })
        case (.array(let rows), .object(let byNumber)), (.object(let byNumber), .array(let rows)):
            .array(rows.enumerated().map { index, row in byNumber[String(index)].map { merged(row, $0) } ?? row })
        case (.null, _): other
        default: one
        }
    }
}
