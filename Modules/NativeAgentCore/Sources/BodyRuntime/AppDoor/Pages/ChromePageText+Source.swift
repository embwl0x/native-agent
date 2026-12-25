import Foundation
import PersistenceCore
// Blueprint: | `ChromePageText+Source.swift` | Source text at Chrome's frame, element and UTF-16 offset, with each select option at its own index |

extension ChromePageText {
    struct SourceRow {
        struct Place: Hashable {
            let document: String
            let frame: Int64
            let element: String
            let option: Int?
        }

        let place: Place?
        let offset: Int
        private let name: String
        private let code: Bool
        private var body: String

        init(_ node: [String: JSONValue], text: String, option: Int? = nil) {
            let start = option == nil ? node["textOffset"] : node["select"]?.objectValue?["optionOffset"]
            let index = start?.strictInt ?? 0
            offset = option == nil ? index : 0
            if let frame = node["frameId"]?.nonnegativeInt64, let document = node["frameDocumentId"]?.nonemptyString,
               let element = node["elementIdentity"]?.nonemptyString, start?.strictInt != nil || (option != nil && start == nil),
               index >= 0, index <= Int.max - (option ?? text.utf16.count) {
                place = Place(document: document, frame: frame, element: element, option: option.map { index + $0 })
            } else { place = nil }
            name = option == nil && index == 0 && node["time"] != .bool(true) ? node["name"]?.stringValue ?? "" : ""
            code = option == nil && node["preformatted"] == .bool(true)
            body = text
        }

        var words: String {
            code ? UntrustedText.neutralized(body) : ChromePageText.label(name: ChromePageText.safe(name), body: ChromePageText.safe(body))
        }

        mutating func include(_ next: Self) -> Bool {
            guard next.offset >= offset else { return false }
            let overlap = body.utf16.count - (next.offset - offset)
            guard overlap >= 0 else { return false }
            if overlap > 0 {
                let shared = min(overlap, next.body.utf16.count)
                guard body.utf16.suffix(overlap).prefix(shared).elementsEqual(next.body.utf16.prefix(shared)) else { return false }
                if shared == next.body.utf16.count { return true }
            }
            body += String(decoding: next.body.utf16.dropFirst(overlap), as: UTF16.self)
            return true
        }
    }

    struct SearchText {
        private var rows: [SourceRow] = []
        private var places: [SourceRow.Place: Int] = [:]

        mutating func include(_ window: [SourceRow]) -> Bool {
            var complete = true
            for row in window {
                if let place = row.place {
                    if let index = places[place] {
                        if rows[index].include(row) { continue }
                        complete = false
                    } else if row.offset != 0 { complete = false }
                    places[place] = rows.count
                } else { complete = false }
                rows.append(row)
            }
            return complete
        }

        var text: String { rows.lazy.map(\.words).filter { !$0.isEmpty }.joined(separator: "\n") }
    }

    static func label(name: String, body: String) -> String {
        guard !name.isEmpty else { return body }
        guard !body.isEmpty, !name.contains(body) else { return name }
        return body.contains(name) ? body : name + " — " + body
    }
}
