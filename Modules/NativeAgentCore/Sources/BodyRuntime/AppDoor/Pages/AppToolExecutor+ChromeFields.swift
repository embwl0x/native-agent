import Foundation
import NativeAgentCore
import MindCore
import MacNerves
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `AppToolExecutor+ChromeFields.swift` | `AppToolExecutor`, `resolveChromeTarget`, `chromeFields`; the row an act names, the fields a call asks for |

extension AppToolExecutor {
    public typealias ChromeRun = (String, [String: JSONValue]) async throws -> JSONValue

    public struct ChromeFields {
        var pairs: [(label: String, value: String)] = []
        var submit: String?
    }

    private static let chromeWants: [String: Set<String>] = [
        "browser.chrome_click": ["click", "fill", "type"], "browser.chrome_double_click": ["double_click", "click", "fill", "type"],
        "browser.chrome_fill": ["fill", "clear"], "browser.chrome_type": ["type"], "browser.chrome_select": ["select"],
        "browser.chrome_keypress": ["keypress"], "browser.chrome_set_checked": ["set_checked"],
        "browser.chrome_wait": ["wait"], "browser.chrome_drag": ["drag"], "browser.chrome_drop_target": ["drop"],
        "browser.chrome_scroll_target": ["scroll"],
    ]

    public func resolveChromeTarget(_ actionId: String, _ input: inout [String: JSONValue], turn: Turn, execution: AppActionExecution) -> JSONValue? {
        guard let refusal = resolveChromeRows(actionId, &input, turn: turn, execution: execution) else { return nil }
        guard case .object(var fields) = refusal else { return refusal }
        fields["effects"] = .string("none")
        fields["provenance"] = .string("raw view · Chrome conversation page bindings and displayed row index; no extension request was sent")
        return .object(fields)
    }

    private func resolveChromeRows(_ actionId: String, _ input: inout [String: JSONValue], turn: Turn, execution: AppActionExecution) -> JSONValue? {
        if actionId == "browser.chrome_scroll" || actionId == "browser.chrome_drag" {
            if actionId == "browser.chrome_drag", let refusal = resolveChromeRow(actionId, &input, turn: turn, execution: execution) { return refusal }
            guard let target = input["target_node_id"], !(target.scalarText ?? "").isEmpty else { return nil }
            var destination = input
            destination["node_id"] = target
            if let refusal = resolveChromeRow(actionId == "browser.chrome_drag" ? "browser.chrome_drop_target" : "browser.chrome_scroll_target",
                &destination, turn: turn, execution: execution) { return refusal }
            input["target_node_id"] = destination["node_id"]
            input["snapshot_id"] = destination["snapshot_id"]
            if actionId == "browser.chrome_scroll" {
                input["tab_id"] = destination["tab_id"]
                input["expected_user_sequence"] = destination["expected_user_sequence"]
            }
            return nil
        }
        return resolveChromeRow(actionId, &input, turn: turn, execution: execution)
    }

    private func resolveChromeRow(_ actionId: String, _ input: inout [String: JSONValue], turn: Turn, execution: AppActionExecution) -> JSONValue? {
        if actionId == "browser.chrome_select", case .string(let one)? = input["values"] { input["values"] = .array([.string(one)]) }
        func qualifier(_ value: JSONValue?) -> String? {
            value?.stringValue?.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let role = qualifier(input["role"]), nearby = qualifier(input["near"])
        let live = ["browser.chrome_click", "browser.chrome_fill", "browser.chrome_select", "browser.chrome_keypress"].contains(actionId)
        if live, input["role"] != nil || input["near"] != nil {
            guard let name = input["node_id"]?.stringValue, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).allSatisfy(\.isNumber),
                  input["role"] == nil || role?.isEmpty == false, input["near"] == nil || nearby?.isEmpty == false,
                  (nearby?.utf16.count ?? 0) <= 240, input["fields"] == nil, input["submit"] == nil else {
                return .object(["ok": .bool(false), "error": .string("bad_input"),
                    "reason": .string("Use role and near with one whole name in node_id. Give nonempty words, at most 240 for near. Nothing was sent.")])
            }
        }
        guard let wants = Self.chromeWants[actionId],
              let node = input["node_id"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines), !node.isEmpty else { return nil }
        if execution.verifyingActCorner != nil { return nil }
        if node.range(of: #"^n\d+$"#, options: .regularExpression) != nil {
            return .object(["ok": .bool(false), "error": .string("internal_node_id"),
                "reason": .string("Internal node ids are not row numbers. Use the row number shown on this page or its label. Nothing was sent.")])
        }
        let tab = Self.chromeTabID(input["tab_id"])
        guard let page = ChromePageMirror.page(tab: tab, dataRoot: securityCenter.dataRoot, session: turn.verifiedSessionID) else {
            if BrowserConnectionMirror.connected == false {
                return ChatToolOutcome.failure(error: BrowserConnectionMirror.refusal(), tool: actionId)
            }
            let read: [String: JSONValue] = tab.map { ["tab_id": .int($0)] } ?? [:]
            let instruction = "Call chrome.snapshot" + (tab.map { " {tab_id: \($0)}" } ?? "") + ", then use a row number or label that read shows."
            return .object(["ok": .bool(false), "error": .string("no_page_read"),
                "reason": .string(instruction + " node_id \"\(node)\" names a row of a page read in this conversation, and "
                    + (tab.map { "tab \($0)" } ?? "this conversation") + " has no read rows held: rows are kept in memory only, so an app "
                    + "relaunch, a read that came back as a picture, or reading many other tabs since lets them go. Nothing was sent."),
                "remedy": .object(["kind": .string("reread"), "instruction": .string(instruction),
                    "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("chrome.snapshot"),
                        "args": .object(read)])])])])
        }
        if input["tab_id"] == nil || input["tab_id"] == .null { input["tab_id"] = .int(page.tab) }
        if input["expected_user_sequence"] == nil || input["expected_user_sequence"] == .null {
            input["expected_user_sequence"] = page.sequence.map(JSONValue.int)
        }
        let given = input["snapshot_id"]?.scalarText ?? ""
        guard given.isEmpty || given == page.snapshotID else {
            return .object(["ok": .bool(false), "error": .string("snapshot_stale"),
                "reason": .string("""
                    The supplied snapshot does not match the page last read. Read the page again with browser.chrome_snapshot. Nothing was sent.
                    """)])
        }
        let byNumber = node.range(of: #"^\d+$"#, options: .regularExpression) != nil
        let observed = ChromePageMirror.find(node, wants: [], in: page)
        func unavailable(_ row: ChromePageMirror.Row) -> JSONValue {
            let reason = row.actionBlock?.reason ?? "This row does not offer the requested action."
            return .object(["ok": .bool(false), "error": .string(row.actionBlock?.code ?? "node_not_actionable"),
                "reason": .string("Row " + (row.number ?? "\"" + ChromePageText.safe(row.label) + "\"") + ": " + reason
                    + " Read the page again with chrome.snapshot before choosing another control. Nothing was sent.")])
        }
        if actionId != "browser.chrome_wait", case .row(let shown) = observed, shown.actionBlock != nil { return unavailable(shown) }
        if byNumber {
            if given.isEmpty { input["snapshot_id"] = .string(page.snapshotID) }
            guard let found = ChromePageMirror.find(node, wants: wants, in: page).row else {
                if case .row(let shown) = observed { return unavailable(shown) }
                let numbers = page.rows.compactMap { $0.number.flatMap(Int.init) }.sorted()
                let range = if let first = numbers.first, let last = numbers.last { "Valid rows on this page: \(first)–\(last)." }
                    else { "This page has no numbered rows." }
                let more = page.text.split(separator: "\n").first { $0.hasPrefix("More: ") }.map(String.init)
                let instruction = range + " Use a shown row or its label. "
                    + (more ?? "Read this tab again with chrome.snapshot {tab_id: \(page.tab)} to see its current rows.")
                let nextInput: [String: JSONValue]
                if let more, let address = more.dropFirst("More: ".count).components(separatedBy: " · ").first {
                    nextInput = ["page": .string("site:" + (URL(string: page.url)?.host ?? "")), "item": .string(address)]
                } else {
                    nextInput = ["action": .string("chrome.snapshot"), "args": .object(["tab_id": .int(page.tab)])]
                }
                let reason = "No row \(node) was shown in this read. \(instruction) Nothing was sent."
                return .object(["ok": .bool(false), "error": .string("no_such_row"), "reason": .string(reason),
                    "remedy": .object(["kind": .string("reread"), "instruction": .string(instruction),
                        "next_call": .object(["tool": .string("app"), "input": .object(nextInput)])])])
            }
            input["node_id"] = .string(found.node)
        } else {
            let verb = actionId.replacingOccurrences(of: "browser.chrome_", with: "").replacingOccurrences(of: "_", with: " ")
            let found: ChromePageMirror.Row
            switch ChromePageMirror.find(node, wants: wants, in: page, role: role, nearby: nearby) {
            case .row(let match):
                found = match
                if live {
                    input["__chrome_by_name"] = .bool(true)
                    input["near"] = nearby.map(JSONValue.string)
                }
            case .ambiguous(let rows):
                return .object(["ok": .bool(false), "error": .string("ambiguous_row"),
                    "reason": .string("More than one row that can \(verb) matches \"\(ChromePageText.safe(node))\": "
                        + ChromePageMirror.named(rows) + ". Use its row number or narrow the name. Nothing was sent.")])
            case .near(let rows):
                return .object(["ok": .bool(false), "error": .string("no_such_row"),
                    "reason": .string("No matching row for \"\(ChromePageText.safe(node))\". Close to it: " + ChromePageMirror.named(rows)
                        + ". Use the row number or the whole label of the one that is meant. Nothing was sent.")])
            case .none:
                switch observed {
                case .row(let shown): return unavailable(shown)
                case .ambiguous(let rows):
                    return .object(["ok": .bool(false), "error": .string("ambiguous_row"),
                        "reason": .string("More than one observed row matches \"\(ChromePageText.safe(node))\": "
                            + ChromePageMirror.named(rows) + ". Use its row number. Nothing was sent.")])
                case .none, .near: break
                }
                let offered = page.rows.filter { row in
                    row.number != nil && !row.acts.isDisjoint(with: wants) && (role == nil || role == row.role.lowercased())
                }
                let choices = offered.isEmpty ? "" : " Available here: " + ChromePageMirror.named(offered) + "."
                return .object(["ok": .bool(false), "error": .string("no_such_row"),
                    "reason": .string("No row named \"\(ChromePageText.safe(node))\" was observed on the page last read ("
                        + ChromePageText.safe(page.title) + ")." + choices + " Nothing was sent.")])
            }
            input["node_id"] = .string(found.node)
            if given.isEmpty { input["snapshot_id"] = .string(page.snapshotID) }
        }
        return nil
    }

    public static func chromeFields(_ input: [String: JSONValue]) throws -> ChromeFields? {
        var fields = ChromeFields()
        func invalid(_ path: String, _ detail: String) -> ToolFailureError {
            ToolFailureError(detail + " Nothing was sent.", argumentPath: path, effects: .none,
                code: "bad_input", status: .refused, recovery: .correctArguments)
        }
        func text(_ value: JSONValue) -> String? {
            switch value {
            case .string(let s): return s
            case .int(let n): return String(n)
            case .double(let n): return n.isFinite ? String(n) : nil
            case .bool(let b): return b ? "true" : "false"
            default: return nil
            }
        }
        switch input["fields"] {
        case .object(let map)?:
            for key in map.keys.sorted() {
                guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let value = map[key].flatMap(text) else {
                    throw invalid("fields.\(key)", "Field \"\(key)\" needs a nonempty label and a string, number or boolean value.")
                }
                fields.pairs.append((label: key, value: value))
            }
        case .string(let line)?:
            for part in line.split(whereSeparator: { $0 == ";" || $0 == "\n" }) {
                if part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                guard let cut = part.firstIndex(where: { $0 == ":" || $0 == "=" }) else {
                    throw invalid("fields", "Field fragment \"\(part)\" needs Label: value or Label=value.")
                }
                let label = part[..<cut].trimmingCharacters(in: .whitespaces)
                guard !label.isEmpty else { throw invalid("fields", "Field fragment \"\(part)\" has no label.") }
                fields.pairs.append((label, part[part.index(after: cut)...].trimmingCharacters(in: .whitespaces)))
            }
        case nil, .null?: break
        default: throw invalid("fields", "fields is an object of scalar values or a Label: value string.")
        }
        switch input["submit"] {
        case .bool(true)?: fields.submit = "enter"
        case .string(let label)?: if !label.isEmpty, label != "false" { fields.submit = label }
        case nil, .null?, .bool(false)?: break
        default: throw invalid("submit", "submit is a button label, row or boolean.")
        }
        return fields.pairs.isEmpty && fields.submit == nil ? nil : fields
    }

    func mirrorChromePage(_ result: JSONValue, projection: ChromePageText.VisiblePageText, turn: Turn, closedBy actionId: String? = nil) {
        guard case .object(let page) = result else { return }
        if actionId == "browser.chrome_close_tab" {
            guard page["tabClosed"] == .bool(true), case .int(let tab)? = page["tabId"] else { return }
            ChromePageMirror.tabClosed(tab)
            return
        }
        if case .int(let tab)? = page["tabId"] { ChromePageMirror.tabLive(tab) }
        guard case .int(let tab)? = page["tabId"], case .string(let id)? = page["snapshotId"],
              let text = projection.text else { return }
        ChromePageMirror.publish(.init(tab: tab, title: ChromePageText.safe(page["title"]?.scalarText ?? ""),
                                       url: ChromePageText.safe(page["url"]?.scalarText ?? ""), snapshotID: id, text: text,
                                       rows: projection.rows, scope: page["reading"]?.objectValue?["scope"]?.stringValue,
                                       document: page["documentId"]?.nonemptyString, sequence: page["userSequence"]?.strictInt64),
                                 dataRoot: securityCenter.dataRoot, session: turn.verifiedSessionID)
    }

    public static func chromePageUnchanged(before: String, after: String) -> Bool {
        func print(_ text: String) -> [String] {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let second = lines.count > 1 ? lines[1] : ""
            let showing = second.range(of: #"showing \d+–\d+ of \d+px"#, options: .regularExpression).map { String(second[$0]) } ?? ""
            return [lines.first ?? "", showing] + chromeRowTexts(lines)
        }
        return print(before) == print(after)
    }

    public static func chromeTabID(_ value: JSONValue?) -> Int64? {
        value?.nonnegativeInt64
    }

    private static func chromeRowTexts<S: StringProtocol>(_ lines: [S]) -> [String] {
        let lines = lines.map { String($0) }
        return ChromePageText.rowRanges(lines).map { range in
            lines[range].joined(separator: "\n").replacingOccurrences(of: #"^\s*\d+  "#, with: "", options: .regularExpression)
        }
    }

    public static func chromeReceiptLine(_ actionId: String, _ obj: [String: JSONValue]) -> String {
        if actionId == "browser.chrome_navigate" { return "Opened in background Chrome." }
        if actionId == "browser.chrome_scroll" {
            func number(_ key: String) -> Int? {
                switch obj[key] { case .int(let n)?: Int(n); case .double(let n)?: Int(n); default: nil }
            }
            let moved = number("movedY") ?? 0, sideways = number("movedX") ?? 0
            let end = obj["atBottom"] == .bool(true) ? "at the bottom" : obj["atTop"] == .bool(true) ? "at the top"
                : number("remainingDown").map { "\($0)px more below" } ?? ""
            if moved == 0, sideways == 0 { return "scroll: nothing moved" + (end.isEmpty ? "" : " (" + end + ")") }
            return "scrolled " + (moved != 0 ? "\(moved > 0 ? "down" : "up") \(abs(moved))px" : "\(sideways > 0 ? "right" : "left") \(abs(sideways))px")
                + (end.isEmpty ? "" : " · " + end)
        }
        return actionId.replacingOccurrences(of: "browser.chrome_", with: "").replacingOccurrences(of: "_", with: " ") + " succeeded"
    }
}
