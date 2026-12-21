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
        includeTextPreviews: Bool = false,
        overview: (receipts: [JSONValue], actions: [JSONValue])? = nil,
        providerReply: (@Sendable ([String: JSONValue]) -> [String: JSONValue])? = nil
    ) -> JSONValue {
        switch retained(handle: handle, dataRoot: dataRoot, turn: turn) {
        case .failure(let refusal): return refusal
        case .loaded(let key, var entry):
            defer { entries[key] = entry }
            return render(&entry, page: page, turn: turn, query: query, pages: pages, includeTextPreviews: includeTextPreviews,
                overview: overview, providerReply: providerReply)
        }
    }

    func observation(_ held: ScriptObservations.Observation, turn: Turn, paths: [String]? = nil,
                     page: Int = 0, query: String? = nil, pages: Int = 1) -> JSONValue {
        do {
            let content = try held.value.serialize(pretty: false)
            var entry = try makeEntry(handle: held.name, content: content, parsed: held.value,
                toolName: ToolNameAliases.ranTool("app", input: held.source.objectValue ?? [:]), originalResultClass: .succeeded,
                sectionBudget: ToolResultSections.pageBudget, conversations: [], omittedBytes: 0, originalBytes: content.utf8.count)
            if let paths { return selected(entry, paths: paths, turn: turn, value: held.value) }
            return render(&entry, page: page, turn: turn, query: query, pages: pages)
        } catch {
            return .object(["status": .string("failed"), "reason": .string("observation_page_unavailable"), "effects": .string("none")])
        }
    }

    private func render(_ entry: inout Entry, page: Int, turn: Turn, query: String?, pages: Int, includeTextPreviews: Bool = false,
                        overview: (receipts: [JSONValue], actions: [JSONValue])? = nil,
                        providerReply: (@Sendable ([String: JSONValue]) -> [String: JSONValue])? = nil) -> JSONValue {
        let handle = entry.handle
        let asked = page
        var page = page
        var batch: [String: JSONValue] = [:]
        var result = readPage(&entry, page: page, query: query) { layout in
            guard let overview else { return }
            batch["steps"] = Self.batchOverview(receipts: overview.receipts, actions: overview.actions, pages: layout)
            batch["step_readback"] = .string("To inspect a step, read app result.page with this result_handle and its section_page as page.")
        }
        var queryPages: JSONValue?
        if page > 0, let query, !ToolResultSections.queryTerms(query).isEmpty, result.objectValue?["reason"] == .string("page_out_of_range") {
            queryPages = result.objectValue?["page_count"]
            page = 0
            result = readPage(&entry, page: 0, query: query)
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
        let textPreviews = includeTextPreviews ? entry.textPreviews : []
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
            object = restarted(object)
            let next = object["next_page"]?.integerValue.flatMap(Int.init(exactly:))
            if next != nil { object["query"] = nil }
            object["next_call"] = next.map { call(at: $0) } ?? .null
            return object
        }
        let room = turn[AnswerRoomPart.self]?.allowance
        if let room, ToolResult(result).said("completed"), bytes(result) + previewBytes + bytes(entry.version) + 1_000 > room.whole {
            let read = result.objectValue ?? [:]
            return .object(restarted(["status": .string("completed"), "result_handle": .string(handle), "page": .int(Int64(page)),
                "page_count": read["page_count"] ?? .null,
                "raw_page_count": .int(Int64(max(1, entry.pageByteOffsets.count - 1))),
                "original_bytes": .int(Int64(entry.originalBytes)),
                "pages_read": .int(0), "next_page": .int(Int64(page)), "has_more": .bool(true), "reading_complete": .bool(false),
                "recovery_only": .bool(true),
                "detail": .string("This answer is full, so this page was not read. Read it with next_call."),
                "next_call": call(at: page)]))
        }
        if pages > 1, case .object(var answer) = result, ToolResult(result).said("completed") {
            let body = query.map { ToolResultSections.queryTerms($0).isEmpty ? "sections" : "matches" } ?? "content"
            let budget = (room?.share ?? ProviderToolResultPage.defaultMaxUTF8Bytes) - previewBytes - 1_000
                - max(0, bytes(result) - bytes(answer[body]))
            let origin = answer["offset"]
            func joinedAnswer(_ lastPage: [String: JSONValue], read: Int) -> [String: JSONValue] {
                func int(_ key: String) -> Int { if case .int(let value)? = lastPage[key] { Int(value) } else { 0 } }
                var joined = lastPage
                joined["pages_read"] = .int(Int64(read))
                joined["offset"] = origin
                let last = int("page")
                joined["page"] = .int(Int64(page))
                if body == "sections" {
                    joined["detail"] = .string(Self.sectionsDetail(first: page, last: last, count: int("page_count"), raw: int("raw_page_count"),
                        displayed: int("displayed_sections"), matching: int("matching_sections"), remaining: int("remaining_sections")))
                }
                if body == "matches" {
                    joined["detail"] = .string(Self.matchesDetail(first: page, last: last, raw: int("raw_page_count"),
                        displayed: int("displayed_matches"), searched: int("searched_sections"), sections: int("section_count"),
                        readAs: lastPage["query_read_as"]?.stringValue.flatMap { ToolResultSections.Search.Reading(rawValue: $0) } ?? .phrase))
                }
                return joined
            }
            var used = bytes(answer[body]), read = 1
            while read < pages, case .int(let next)? = answer["next_page"] {
                let more = readPage(&entry, page: Int(next), query: query)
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
                    guard bytes(.object(candidate)) <= ProviderToolResultPage.defaultMaxUTF8Bytes else { break }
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
        var args: [String: JSONValue] = ["view": .string("receipts")]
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

    private enum Retained {
        case loaded(URL, Entry)
        case failure(JSONValue)
    }

    private func retained(handle: String, dataRoot: URL, turn: Turn) -> Retained {
        guard validHandle(handle) else {
            return .failure(unavailable(handle: handle, reason: "result_handle_unavailable"))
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
                return .failure(unavailable(handle: handle, reason: missing ? "result_handle_unavailable" : "result_spill_unreadable",
                    cause: error.localizedDescription))
            }
        }
        guard let entry = entries[key] else { return .failure(unavailable(handle: handle, reason: "result_handle_unavailable")) }
        guard mayRead(conversations: entry.conversations, turn: turn) else {
            return .failure(.object(["status": .string("refused"), "effects": .string("none"), "reason": .string("result_not_in_conversation"),
                "detail": .string("A turn steered by an untrusted source reads only results produced in its own conversation. No body was disclosed.")]))
        }
        return .loaded(key, entry)
    }

    private func readPage(_ entry: inout Entry, page: Int, query: String?,
                          prepareSections: ([[JSONValue]]) -> Void = { _ in }) -> JSONValue {
        let handle = entry.handle
        if let query, !ToolResultSections.queryTerms(query).isEmpty {
            var search = entry.search?.query == query ? entry.search! : ToolResultSections.Search(query: query, budget: entry.sectionBudget)
            entry.search = nil
            search.fill(through: page, entry.sectionProjection)
            entry.search = search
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
                "offset": .int(Int64(search.pages[..<page].reduce(0) { $0 + $1.count })),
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
            prepareSections(pages)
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
                "page": .int(Int64(page)), "page_count": .int(Int64(pages.count)), "offset": .int(Int64(counts[page])),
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
            "offset": .int(Int64(startByte)), "unit": .string("bytes"),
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
        switch retained(handle: handle, dataRoot: dataRoot, turn: turn) {
        case .failure(let refusal): return refusal
        case .loaded(_, let entry): return selected(entry, paths: paths, turn: turn, value: nil)
        }
    }

    private func selected(_ entry: Entry, paths: [String], turn: Turn, value: JSONValue?) -> JSONValue {
        let handle = entry.handle
        func failed(_ reason: String, _ hint: String) -> JSONValue {
            .object(["status": .string("failed"), "effects": .string("none"), "reason": .string(reason), "result_handle": .string(handle),
                     "recovery_hint": .string(hint)])
        }
        guard entry.omittedBytes == 0, let whole = value ?? (try? JSONDecoder().decode(JSONValue.self, from: entry.content)) else {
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
