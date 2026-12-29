import Foundation
import NativeAgentCore
import DeskCore
import MacNerves
import PersistenceCore
import SenseCore
// Blueprint: | `AppToolExecutor+ChromeReadback.swift` | The rows after a refused press, the page a wait hands back and scrolled windows joined by element |

extension AppToolExecutor {
    typealias ChromeReadback = (snapshot: JSONValue?, text: String, projection: ChromePageText.VisiblePageText?, failure: JSONValue?)

    static func changedChromeTarget(_ press: ChromePressing, code: String, result: [String: JSONValue], read: ChromeReadback) -> JSONValue {
        var fields = result
        fields["ok"] = .bool(false)
        fields["outcome"] = .string("refused")
        fields["effects"] = .string("none")
        fields["dispatched"] = .bool(false)
        fields["failure_code"] = .string(code)
        let cause = result["error"]?.objectValue?["message"]?.nonemptyString
        fields["message"] = .string(cause.map(ChromePageText.safe) ?? "I couldn’t confirm the control, so I didn’t press it.")
        if case .object(var receipt)? = fields["receipt"] {
            if read.snapshot != nil, receipt["retry"] == .string("fresh_snapshot_required") { receipt["retry"] = nil }
            fields["receipt"] = .object(receipt)
        }
        guard let snapshot = read.snapshot, let projection = read.projection, snapshot.objectValue?["snapshotId"] != nil else {
            fields["page"] = read.snapshot
            fields["page_error"] = read.failure
            fields["readback_note"] = .string(read.text)
            return .object(fields)
        }
        do {
            let page = try ChromePageText.envelope(snapshot, rendered: read.text, projection: projection, turn: press.turn)
            fields["page"] = SenseDoor.signedRaw(page, line: "raw view · builtin-chrome · after a refused press")
            let view = page.objectValue
            let viewport = snapshot.objectValue?["viewport"]?.objectValue
            let reading = snapshot.objectValue?["reading"]?.objectValue
            let atStart = viewport?["scrollX"]?.finiteDoubleValue == 0 && viewport?["scrollY"]?.finiteDoubleValue == 0
            let wholePage = reading?["scope"] == .string("page") && reading?["viewportObservationId"]?.stringValue == nil && view?["find"] == nil
            let complete = view?["status"] == .string("completed") && view?["has_more"] == .bool(false) && view?["truncated"] == .bool(false)
            let arrived = reading?["arrival"]?.objectValue?["by"]?.nonemptyString != nil
            let full = atStart && wholePage && complete && arrived && view?["rendering"]?.objectValue?["loaded"] == .bool(true)
            func choice(_ row: ChromePageMirror.Row) -> JSONValue {
                var item: [String: JSONValue] = ["label": .string(row.label), "role": .string(row.role)]
                item["node_id"] = row.number.map(JSONValue.string)
                item["blocked"] = row.actionBlock.map { .string($0.code) }
                item["near"] = row.nearby.map(JSONValue.string)
                return .object(item)
            }
            func change(_ old: ChromePageMirror.Row, identity: String?) -> JSONValue {
                let same = projection.rows.filter { identity != nil && $0.place != nil && $0.identity == identity }
                let name = ChromePageMirror.norm(old.label)
                let candidates = same.isEmpty ? projection.rows.filter { !name.isEmpty && $0.role == old.role && ChromePageMirror.norm($0.label) == name } : same
                let matches = candidates.filter { $0.number != nil }
                let status: String
                if matches.isEmpty { status = full && candidates.isEmpty ? "gone" : "unseen" }
                else if candidates.count > 1 { status = "ambiguous" }
                else { status = same.isEmpty ? "same_name" : "same_element" }
                return .object(["before": choice(old), "status": .string(status), "choices": .array(matches.map(choice))])
            }
            var changes: [String: JSONValue] = [:]
            if let terms = chromeTerms(press.asked, tool: press.tool, turn: press.turn) {
                changes["source"] = change(.init(node: "", role: terms.role, label: terms.control, acts: [], number: terms.row), identity: terms.identity)
                if let onto = terms.onto, let role = terms.ontoRole {
                    changes["destination"] = change(.init(node: "", role: role, label: onto, acts: []), identity: terms.ontoIdentity)
                }
            } else {
                changes["source"] = press.row.map { change($0, identity: $0.identity) }
                changes["destination"] = press.onto.map { change($0, identity: $0.identity) }
            }
            if !changes.isEmpty { fields["current_rows"] = .object(changes) }
        } catch { fields["page_error"] = ChatToolOutcome.failure(error: error, tool: "browser.chrome_snapshot") }
        return .object(fields)
    }

    static func chromeWaitPage(_ input: [String: JSONValue]) -> JSONValue {
        var page: [String: JSONValue] = ["scope": .string(input["scope"]?.scalarText == "page" ? "page" : "main_content")]
        if let value = ToolArguments.integerArgument(input["max_nodes"]) { page["maxNodes"] = .int(Int64(value)) }
        if let value = ToolArguments.integerArgument(input["max_text_chars"]) { page["maxTextChars"] = .int(Int64(value)) }
        return .object(page)
    }

    func waitedChromePage(_ page: JSONValue?, notRead: String?, turn: Turn) -> ChromeReadback {
        if let notRead { return (nil, "No page attached: " + notRead, nil, nil) }
        guard let page, case .object(let fields) = page else {
            return (nil, "The wait returned no page. Call browser.chrome_snapshot.", nil, nil)
        }
        let projection = ChromePageText.project(page, turn: turn)
        if let mode = fields["read_mode"]?.scalarText, ["picture", "none"].contains(mode) {
            return (page, (fields["text"] ?? fields["note"])?.scalarText ?? "This page has no DOM text.", projection, nil)
        }
        guard let text = projection.text else {
            let failure = fields["error"]?.objectValue
            let cause = failure?["message"]?.nonemptyString.map { " (" + ChromePageText.safe($0) + ")" } ?? ""
            return (nil, "The page could not be read when the wait ended" + cause + ". Call browser.chrome_snapshot.", projection,
                failure.map { JSONValue.object($0.merging($0["details"]?.objectValue ?? [:]) { named, _ in named }.filter { $0.key != "details" }) })
        }
        mirrorChromePage(page, projection: projection, turn: turn)
        return (page, text, projection, nil)
    }

    func chromeTabNote(_ tab: Int64?, turn: Turn) -> String? {
        guard let tab, let session = turn.verifiedSessionID,
              ChromeConversationTabs.of(securityCenter.dataRoot).current(session) != tab else { return nil }
        return "This read is of tab \(tab), which is not this conversation's tab. Name tab_id: \(tab) to go on with it."
    }

    static func joinScrolledRows(_ page: String, rows: [ChromePageMirror.Row], before: ChromePageMirror.Page, viewportChanged: Bool?,
                                 scrolled: [String: JSONValue], snapshot: JSONValue?) -> (text: String, window: JSONValue) {
        let held = Dictionary(scrolledRows(before.text, before.rows).rows.compactMap { row in row.identity.map { ($0, row.words) } },
            uniquingKeysWith: { first, _ in first })
        let (lines, ranges, shown) = scrolledRows(page, rows)
        var repeated = Set(shown.indices.filter { index in shown[index].identity.flatMap { held[$0] } == shown[index].words })
        let named = Set(shown.indices.filter { !repeated.contains($0) }.compactMap { shown[$0].sameTextAs })
        repeated = repeated.filter { !named.contains(shown[$0].number) }
        let new = shown.count - repeated.count
        let folded = snapshot?.objectValue?["readMore"].map { $0 != .null } ?? false
        let endSeen = scrolled["atBottom"] == .bool(true) && !folded
        let window: JSONValue = .object(["rows_in_view": .int(Int64(shown.count)), "already_read": .int(Int64(repeated.count)),
            "new_rows": .int(Int64(new)), "end_seen": .bool(endSeen)])
        var note = new == 0
            ? (viewportChanged == false ? "Nothing new came into view: the viewport is unchanged."
                : "The viewport \(viewportChanged == true ? "changed" : "could not be compared"); every row in view was in the previous read.")
            : repeated.isEmpty ? "\(new) rows in view, none of them in the previous read."
                : "\(new) new rows; \(repeated.count) rows already in the previous read are left out here; act on them by label."
        note += endSeen ? " The end of the page was seen." : " The end of the page was not seen"
            + (folded ? ": this window has more, at the address below." : ": scroll on for more.")
        let covered = new == 0 ? Set<Int>() : repeated
        var kept: [String] = [], at: Int?, index = 0, row = 0
        while index < lines.count {
            if row < ranges.count, ranges[row].lowerBound == index {
                if !covered.contains(row) { kept.append(contentsOf: lines[ranges[row]]) }
                index = ranges[row].upperBound; row += 1
                at = kept.count
            } else { kept.append(lines[index]); index += 1 }
        }
        kept.insert("(" + note + ")", at: at ?? kept.count)
        return (kept.joined(separator: "\n"), window)
    }

    private static func scrolledRows(_ page: String, _ rows: [ChromePageMirror.Row])
        -> (lines: [String], ranges: [Range<Int>], rows: [(number: String, words: String, identity: String?, sameTextAs: String?)]) {
        let identities = Dictionary(rows.compactMap { row in row.number.flatMap { number in row.identity.map { (number, $0) } } },
            uniquingKeysWith: { first, _ in first })
        let lines = page.components(separatedBy: "\n")
        let ranges = ChromePageText.rowRanges(lines)
        let shown = ranges.map { range in
            let text = lines[range].joined(separator: "\n")
            let number = String(text.drop { $0 == " " }.prefix { $0.isNumber })
            let words = text.replacingOccurrences(of: #"^\s*\d+  "#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\]\(\d+\)"#, with: "]", options: .regularExpression)
            let same = words.range(of: #"Same text as row \d+\."#, options: .regularExpression)
                .map { String(words[$0].filter(\.isNumber)) }
            let comparable = same == nil ? words : words.replacingOccurrences(of: #"Same text as row \d+\."#, with: "Same text.", options: .regularExpression)
            return (number: number, words: comparable, identity: identities[number], sameTextAs: same)
        }
        return (lines, ranges, shown)
    }
}
