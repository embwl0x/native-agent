import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `AppToolExecutor+ChromeSearch.swift` | Read the windows of one Chrome results document while its tab is held |

extension AppToolExecutor {
    func captureSearch(_ first: ChromeReadback, tab: Int64, reading: UUID, navigation: [String: JSONValue], sequence: JSONValue?,
                       surface: String, turn: Turn, execution: AppActionExecution) async -> (page: JSONValue, links: JSONValue) {
        var current = first
        let document = navigation["documentId"] ?? first.snapshot?.objectValue?["documentId"]
        let url = navigation["url"]
        var page: [String: JSONValue] = ["status": .string("completed")]
        page["url"] = url
        page["title"] = navigation["title"]
        page["document_id"] = document
        var windows = 0
        var rows = ChromePageText.SearchText(), links: [JSONValue] = [], gaps: [String] = []
        var destinations = Set<String>()
        var pending: [JSONValue] = [], visited = Set<JSONValue>()
        func gap(_ reason: String, _ detail: String) {
            page["status"] = .string("partial")
            if page["reason"] == nil { page["reason"] = .string(reason) }
            gaps.append("Window \(windows + 1) – " + detail)
        }
        while !Task.isCancelled {
            guard ChromePageMirror.reading(tab) == reading else {
                gap("tab_taken", "I no longer hold this tab.")
                break
            }
            guard let snapshot = current.snapshot?.objectValue, let projection = current.projection, projection.text != nil else {
                let cause = current.failure.flatMap { ChatToolOutcome.explanation($0) }
                let code = current.failure?.objectValue?["failure_code"]?.nonemptyString ?? "read_unavailable"
                gap(code, cause ?? current.snapshot?.objectValue?["reading"]?.objectValue?["reason"]?.stringValue ?? "No readable results window.")
                page["remedy"] = current.failure?.objectValue?["remedy"]
                if code == "chrome_disconnected" { page["reason"] = .string(code) }
                break
            }
            guard snapshot["tabId"] == .int(tab), let sequence, sequence.strictInt64 != nil, snapshot["userSequence"] == sequence else {
                gap("tab_taken", "I could not confirm ownership of the same tab.")
                break
            }
            guard document?.nonemptyString != nil, snapshot["documentId"] == document, url?.nonemptyString != nil, snapshot["url"] == url else {
                gap("page_changed", "I could not confirm the same results document.")
                break
            }
            page["title"] = snapshot["title"]
            let more = snapshot["readMore"].flatMap { $0 == .null ? nil : $0 }
            let coverage = ChromePageText.coverage(snapshot, projection: projection, hasNext: more != nil)
            if let wall = coverage["access"] {
                page["access"] = wall
                page["status"] = .string("blocked")
                page["reason"] = coverage["reason"]
                page["error"] = .string("I reached an access page before I could finish reading the results.")
                break
            }
            if coverage["page_moved"] == .bool(true) {
                gap("page_moved", "The page moved during the read.")
                break
            }
            if !rows.include(projection.sourceRows) {
                gap("source_position_lost", "I couldn't place every result in the document.")
            }
            for link in projection.links where destinations.insert(link.url).inserted {
                links.append(.object(["title": .string(link.title), "url": .string(link.url)]))
            }
            if coverage["status"] != .string("completed") {
                var reasons = projection.gaps.named
                if projection.gaps.unknown { reasons.append("Coverage unknown.") }
                if let missing = coverage["still_arriving"]?.stringValue { reasons.append(missing) }
                if projection.sourceRows.isEmpty { reasons.append("No readable source rows.") }
                reasons += JSONValue.stringArray(coverage["truncation_reasons"])
                gap(coverage["reason"]?.stringValue ?? "incomplete_read", reasons.isEmpty ? "Incomplete coverage." : reasons.joined(separator: " "))
            }
            windows += 1
            if let more { pending.append(more) }
            for case .object(let node) in (snapshot["nodes"]?.arrayValue ?? []).reversed() {
                if let cursor = node["more"], cursor != .null { pending.append(cursor) }
            }
            guard let cursor = pending.popLast() else { break }
            guard let place = cursor.objectValue, place["tabId"] == .int(tab), place["documentId"] == document,
                  place["url"] == url, place["frameDocumentId"]?.nonemptyString != nil, visited.insert(cursor).inserted else {
                gap("continuation_lost", "The reading place was missing, changed or repeated.")
                break
            }
            current = await freshChromePage(after: "browser.chrome_snapshot", tab: tab, sequence: sequence, input: [:], surface: surface,
                navigationDocument: document, navigationURL: url, continuation: cursor, sourceOnly: true, turn: turn) { id, input in
                    try await self.browserActionRunner(id, false, input, turn, execution)
                }
        }
        if !gaps.isEmpty { page["gaps"] = .array(gaps.map(JSONValue.string)) }
        let text = rows.text
        if !text.isEmpty { page["text"] = .string(text) }
        return (SenseDoor.signedRaw(.object(page), line: "raw view · builtin-chrome · \(windows) search windows"), .array(links))
    }
}
