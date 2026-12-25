import Foundation
import MacNerves
import MindCore
import PersistenceCore
import SenseCore
// Blueprint: | `WindowLooks.swift` | Compare the text read from one window across the turn's direct calls and action lists, keeping the fresh frame, coverage and exact page within reach |

struct WindowLooks {
    typealias Fields = [String: JSONValue]
    private struct Window: Hashable {
        let pid: Int
        let number: Int
        let part: String?
    }

    private var earlier: ReversedCollection<[ToolDispatchRecord]>.Iterator
    private var last: [Window: Substring] = [:]

    init(prior: [ToolDispatchRecord]) { earlier = prior.reversed().makeIterator() }

    private static func reading(_ fields: Fields, sent: Fields) -> (Window, Substring, Substring)? {
        guard sent["action"] == .string("mac.look"), fields["ok"] == .bool(true),
              !ToolResult.cutShort(fields), let detail = fields["detail"]?.objectValue,
              let pid = detail["window_pid"]?.exactIntegerValue, pid > 0,
              let number = detail["window_id"]?.exactIntegerValue, number > 0,
              let frame = detail["frame_id"]?.stringValue, !frame.isEmpty,
              let place = fields["sense_place"]?.stringValue,
              case .object(let address)? = try? JSONValue.parse(Data(place.utf8)),
              address["__sense_screen_frame"] == .string(frame),
              let text = fields["text"]?.stringValue,
              let boundary = text.range(of: "\n" + SenseScreenThings.accessibilityReadLine + "\n") else { return nil }
        let window = Window(pid: pid, number: number, part: sent["args"]?.objectValue?["part"]?.stringValue)
        return (window, text[..<boundary.upperBound], text[boundary.upperBound...])
    }

    private mutating func remember(_ fields: Fields, sent: Fields) {
        if let (window, _, body) = Self.reading(fields, sent: sent), last[window] == nil { last[window] = body }
    }

    mutating func show(_ shown: inout Fields, receipt: Fields, sent: Fields) {
        guard let (window, header, body) = Self.reading(receipt, sent: sent) else { return }
        while last[window] == nil, let call = earlier.next() {
            guard call.name == "app", let fields = call.result.objectValue else { continue }
            if let steps = call.input["actions"]?.arrayValue, let rows = fields["receipts"]?.arrayValue {
                for row in rows.reversed() {
                    guard let step = row.objectValue, let request = ReceiptSteps.request(step["step"], in: steps) else { continue }
                    remember(step, sent: request)
                }
            } else { remember(fields, sent: call.input) }
        }
        guard let previous = last.updateValue(body, forKey: window), receipt["things"] == nil else { return }
        shown["text"] = .string(String(header) + Self.changes(from: previous, to: body))
    }

    private static func changes(from previous: Substring, to body: Substring) -> String {
        let old = previous.split(separator: "\n", omittingEmptySubsequences: false)
        let new = body.split(separator: "\n", omittingEmptySubsequences: false)
        var start = 0, tail = 0
        let common = min(old.count, new.count)
        while start < common, old[start].utf8.elementsEqual(new[start].utf8) { start += 1 }
        while start + tail < common, old[old.count - tail - 1].utf8.elementsEqual(new[new.count - tail - 1].utf8) { tail += 1 }
        let changed = new[start..<(new.count - tail)]
        let replaced = old.count - start - tail
        let change = changed.isEmpty && replaced == 0
            ? "All \(start) lines below match my last read."
            : "Matching lines before and after: \(start), \(tail). I read \(changed.count) lines in place of \(replaced)."
        let note = change + " For full text pass the sense_place object as mac.look args."
        return note + (changed.isEmpty ? "" : "\n" + changed.joined(separator: "\n"))
    }
}
