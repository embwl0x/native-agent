import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChromeLooks.swift` | Whole Chrome readings still shown this turn, across actions and numbered steps. Only the page's words can give way to a difference. |

struct ChromeLooks {
    private typealias Fields = [String: JSONValue]
    private struct Reading {
        let index: Int?
        let wrapped: Bool
        let attached: Bool
        let page: Fields

        func matches(_ other: Reading) -> Bool {
            ["tab_id", "document_id", "scope", "viewport_id", "url", "gaps", "sense_place", "has_more"].allSatisfy { page[$0] == other.page[$0] }
                && ["text", "sense_page"].allSatisfy { (page[$0] == nil) == (other.page[$0] == nil) }
        }

        func showing(_ change: String, since earlier: Reading, in receipt: JSONValue) -> JSONValue {
            guard var row = receipt.objectValue else { return receipt }
            var body = wrapped ? row["result"]?.objectValue ?? [:] : row
            var short = page
            for key in ["text", "sense_page", "bytes", "source_bytes"] { short[key] = nil }
            short["changes"] = .string(change)
            short["since"] = earlier.page["snapshot_id"]
            if attached { body["page"] = .object(short) } else { body = short }
            if wrapped { row["result"] = .object(body) } else { row = body }
            return .object(row)
        }
    }

    private let readings: [Reading]
    private let shown: JSONValue

    init?(_ call: ToolDispatchRecord, content: String) {
        let action = call.input["action"]?.stringValue ?? ToolNameAliases.appAction(call.name)
        guard call.input["script"] == nil,
              action?.hasPrefix("chrome.") == true || call.input["actions"]?.arrayValue?.contains(where: {
                  $0.objectValue?["action"]?.stringValue?.hasPrefix("chrome.") == true
              }) == true,
              let shown = try? JSONValue.parse(Data(content.utf8)), let fields = shown.objectValue,
              fields["provider_projection"] == nil, fields["full_result_in_transcript"] != .bool(false),
              !ChatToolDispatchTracer.isPreview(tool: call.name, input: call.input) else { return nil }
        self.shown = shown
        if let steps = call.input["actions"]?.arrayValue, let rows = fields["receipts"]?.arrayValue {
            readings = rows.enumerated().compactMap { index, row in
                guard let sent = ReceiptSteps.request(row.objectValue?["step"], in: steps) else { return nil }
                return Self.reading(row, sent: sent, tool: call.name, index: index)
            }
        } else {
            readings = [Self.reading(shown, sent: call.input, tool: call.name, index: nil)].compactMap { $0 }
        }
        if readings.isEmpty { return nil }
    }

    private static func reading(_ value: JSONValue, sent: Fields, tool: String, index: Int?) -> Reading? {
        let args = sent["args"]?.objectValue ?? sent
        guard let action = sent["action"]?.stringValue.map(ToolNameAliases.actionKey) ?? ToolNameAliases.appAction(tool),
              action.hasPrefix("chrome."), action != "chrome.scroll", args["more"] == nil, args["find"] == nil,
              let row = value.objectValue, row["error"] == nil, row["provider_projection"] == nil else { return nil }
        let wrapped = row["result"]?.objectValue != nil
        let body = row["result"]?.objectValue ?? row
        let attached = action != "chrome.snapshot"
        guard let page = attached ? body["page"]?.objectValue : body,
              page["tab_id"]?.exactIntegerValue != nil, page["document_id"]?.nonblankString != nil,
              page["snapshot_id"]?.nonblankString != nil, page["url"]?.nonblankString != nil,
              page["scope"] == .string("main_content") || page["scope"] == .string("page"),
              page["version"]?.nonblankString != nil, page["page_moved"] == .bool(false),
              page["still_arriving"] == nil, page["navigation_ended"] == nil, page["find"] == nil,
              page["gaps"]?.arrayValue?.isEmpty == true, page["ok"] != .bool(false), page["error"] == nil,
              page["status"] != .string("partial"), page["status"] != .string("empty_window"), page["partial"] != .bool(true),
              page["has_more"] == .bool(false) || (page["has_more"] == .bool(true) && page["next"]?.objectValue != nil),
              page["truncated"] != .bool(true) || page["has_more"] == .bool(true),
              page["full_result_retained"] != .bool(false), page["reply_truncated"] != .bool(true),
              (page["omitted_bytes"]?.integerValue ?? 0) == 0,
              page["text"]?.nonblankString != nil || page["sense_page"]?.nonblankString != nil else { return nil }
        return Reading(index: index, wrapped: wrapped, attached: attached, page: page)
    }

    func compared(prior: [ToolDispatchRecord]) -> JSONValue? {
        var earlier = prior.reversed().makeIterator()
        var held: [Reading] = []
        var result = shown
        for reading in readings {
            defer { held.insert(reading, at: 0) }
            while !held.contains(where: reading.matches), let call = earlier.next() {
                guard call.lookHeld, let text = call.wholeLook, call.input["script"] == nil,
                      let previous = Self(call, content: text) else { continue }
                held.append(contentsOf: previous.readings.reversed())
            }
            guard let before = held.first(where: reading.matches) else { continue }
            let same = reading.page["version"] == before.page["version"] && reading.page["rendering"] == before.page["rendering"]
            let whole = [reading, before].allSatisfy { $0.page["has_more"] == .bool(false) && !ToolResult.cutShort($0.page) }
            guard same || whole else { continue }
            func words(_ read: Reading) -> JSONValue {
                .object(read.page.filter { $0.key == "text" || $0.key == "sense_page" || $0.key == "rendering" })
            }
            let news = WorkRows.news(in: words(reading), since: words(before), primary: nil, looked: [],
                matching: true, partial: false, action: "chrome.snapshot")
            guard whole || news == nil else { continue }
            let change = news ?? (same ? "Nothing changed." : "The page version changed. The words are the same.")
            if let index = reading.index, var fields = result.objectValue, var rows = fields["receipts"]?.arrayValue {
                rows[index] = reading.showing(change, since: before, in: rows[index])
                fields["receipts"] = .array(rows)
                result = .object(fields)
            } else {
                result = reading.showing(change, since: before, in: result)
            }
        }
        return result == shown ? nil : result
    }
}
