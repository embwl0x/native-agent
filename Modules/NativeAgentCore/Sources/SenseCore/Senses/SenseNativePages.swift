import Foundation
import PersistenceCore
import NativeAgentCore
import Synchronization
// Blueprint: | `SenseNativePages.swift` | Bounded projection over native sense pages and rows |

public enum SenseNativePages {
    /// Keep structural paths private in captured material; agent addresses carry only readable fragments.
    public static func chromeAddress(host: String, url: String, fragment: String? = nil) -> String {
        guard let parts = URLComponents(string: url) else { return "site:" + host.lowercased() }
        let base = "site:" + host.lowercased() + (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath)
            + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        return fragment.map { base + "#" + $0 } ?? base
    }

    private struct ChromePlaces {
        var entries: [String: (arguments: [String: JSONValue], url: String)] = [:]
        var order: [String] = []
    }
    private static let chromePlaces = Mutex(ChromePlaces())

    /// Bind reading positions to the served conversation and tab so recycled elements cannot delete them.
    public static func chromeContinuation(_ page: [String: JSONValue], cursor: JSONValue, scope: String, alias: String? = nil) -> String? {
        guard case .object(let fields) = cursor, case .string(let url)? = page["url"],
              let host = URL(string: url)?.host, case .int(let tab)? = page["tabId"], tab >= 0,
              case .string(let document)? = page["documentId"], !document.isEmpty,
              case .string(let frameDocument)? = fields["frameDocumentId"], !frameDocument.isEmpty,
              fields["tabId"] == .int(tab), fields["documentId"] == .string(document),
              case .string(let layer)? = fields["readLayer"], ["content", "overlay"].contains(layer),
              case .int(let frame)? = fields["frameId"], frame >= 0,
              let encoded = try? cursor.serialize(pretty: false) else { return nil }
        let fragment: String
        if case .object(let place)? = fields["position"] {
            let coordinates = ["scrollX", "scrollY", "distance", "y", "x", "ordinal"].compactMap { key -> String? in
                switch place[key] {
                case .int(let value)?: return String(value)
                case .double(let value)? where value.isFinite: return String(value)
                default: return nil
                }
            }
            guard coordinates.count == 6 else { return nil }
            let column = place["complementary"] == .bool(true) ? "complementary-" : ""
            let anchor: String
            if case .object(let value)? = fields["anchor"], case .string(let identity)? = value["identity"],
               case .string(let key)? = value["key"] { anchor = "-\(identity)-\(key)" }
            else { anchor = "" }
            fragment = column + "view-\(frame)-" + coordinates.joined(separator: "_") + anchor
        } else {
            guard fields["textOffset"] == nil, fields["optionOffset"] == nil else { return nil }
            fragment = "view-\(frame)"
        }
        var position: [String] = []
        for key in ["textOffset", "optionOffset"] {
            if case .int(let offset)? = fields[key], offset > 0 { position.append("\(key)=\(offset)") }
        }
        let canonical = chromeAddress(host: host, url: url,
            fragment: "tab-\(tab)-document-\(document)-frame-document-\(frameDocument)-\(layer)-" + fragment)
            + "?read=more" + (position.isEmpty ? "" : "&" + position.joined(separator: "&"))
        // Bind redirects by captured tab and page position because grown views may retain the requested URL spelling.
        if let alias {
            guard alias.hasPrefix("site:" + host.lowercased() + "/"),
                  alias.split(separator: "#", maxSplits: 1).last == canonical.split(separator: "#", maxSplits: 1).last else { return nil }
        }
        let address = alias ?? canonical
        var arguments: [String: JSONValue] = ["tab_id": .int(tab), "more": .string(encoded)]
        if case .object(let reading)? = page["reading"] { arguments["scope"] = reading["scope"] }
        let key = scope + "\u{0}" + String(tab) + "\u{0}" + address
        return chromePlaces.withLock { chromePlaces in
            chromePlaces.order.removeAll { $0 == key }
            chromePlaces.order.append(key)
            chromePlaces.entries[key] = (arguments, url)
            while chromePlaces.order.count > 1024 {
                chromePlaces.entries.removeValue(forKey: chromePlaces.order.removeFirst())
            }
            return address
        }
    }

    public static func chromeContinuationArguments(_ address: String, scope: String, tab: Int64? = nil) throws -> [String: JSONValue] {
        return try chromePlaces.withLock { chromePlaces in
            let prefix = scope + "\u{0}"
            let matches = chromePlaces.entries.filter { key, value in
                key.hasPrefix(prefix) && key.hasSuffix("\u{0}" + address)
                    && (tab == nil || value.arguments["tab_id"] == tab.map(JSONValue.int))
            }
            guard matches.count == 1, let match = matches.first else {
                throw SenseFailure(code: "invalid_address", message: matches.isEmpty
                    ? "This reading place is no longer available; read the page again. raw view · private Chrome reading-place bindings; no page was read."
                    : """
                        This reading place belongs to more than one held tab; supply its tab_id. raw view · private Chrome reading-place bindings; no page was \
                        read.
                        """)
            }
            return match.value.arguments
        }
    }

    public static func chromeThings(_ snapshot: JSONValue) throws -> [NativeThing] {
        guard case .object(let page) = snapshot, let url = page["url"]?.stringValue,
              let host = URL(string: url)?.host, case .array(let nodes)? = page["nodes"] else { return [] }
        guard nodes.allSatisfy({ value in
            guard case .object(let node) = value, let fragment = node["addressFragment"]?.stringValue else { return false }
            return !fragment.isEmpty
        }) else {
            throw SenseFailure(code: "reader_update_required", message: """
                Chrome's reader has no readable places; extension 0.4.20 is required. raw view · the captured Chrome reader did not supply element places; \
                no native page was served.
                """)
        }
        return nodes.compactMap { value in
            guard case .object(let node) = value, let fragment = node["addressFragment"]?.stringValue else { return nil }
            var verbs: [String] = []
            if case .array(let actions)? = node["actions"] { verbs = actions.compactMap { $0.stringValue }.filter { ["click", "fill", "select"].contains($0) } }
            if case .object(let states)? = node["states"], states["disabled"] == .bool(true) || states["blockedByModal"] == .bool(true) { verbs = [] }
            let name = [node["name"]?.stringValue, node["text"]?.stringValue, node["url"]?.stringValue].compactMap { $0 }.first { !$0.isEmpty } ?? "element"
            return NativeThing(name: name, kind: node["role"]?.stringValue ?? node["kind"]?.stringValue ?? "element",
                address: chromeAddress(host: host, url: url, fragment: fragment), verbs: verbs)
        }
    }

    public static func window(_ page: NativePage, arguments: [String: JSONValue]) throws -> NativePage {
        if SenseScreenThings.isNativeScreenPage(page) {
            guard page.things.allSatisfy({ page.text.contains("[" + SenseScreenThings.printed($0.address) + "]") }) else {
                throw SenseFailure(code: "bad_output", message: "The native screen action index does not match its page.")
            }
            return try screenWindow(page, arguments: arguments)
        }
        let bytes = Array(page.text.utf8)
        let offset: Int = if case .int(let n)? = arguments["__sense_text_offset"] { Int(exactly: n) ?? -1 } else { 0 }
        guard offset >= 0, offset <= bytes.count,
              offset == bytes.count || bytes[offset] & 0xc0 != 0x80 else {
            throw SenseFailure(code: "invalid_address", message: "The native page cursor is invalid.")
        }
        var end = min(bytes.count, offset + NativePage.maximumTextBytes)
        while end < bytes.count, bytes[end] & 0xc0 == 0x80 { end -= 1 }
        var result = page
        result.text = String(decoding: bytes[offset..<end], as: UTF8.self)
        let thingOffset: Int = if case .int(let n)? = arguments["__sense_thing_offset"] { Int(exactly: n) ?? -1 } else { 0 }
        guard thingOffset >= 0, thingOffset <= page.things.count else {
            throw SenseFailure(code: "invalid_address", message: "The native page thing cursor is invalid.")
        }
        let thingEnd = min(page.things.count, thingOffset + 80)
        result.things = Array(page.things[thingOffset..<thingEnd])
        if end < bytes.count || thingEnd < page.things.count {
            var next = arguments
            next["__sense_text_offset"] = .int(Int64(end))
            next["__sense_thing_offset"] = .int(Int64(thingEnd))
            result.more = try JSONValue.object(next).serialize(pretty: false)
            result.folded.append(thingEnd < page.things.count ? "Remaining raw view and things" : "Remaining raw view")
        }
        return result
    }

    /// Page text and things with one frozen cursor so neither budget can lose or repeat a control.
    private static func screenWindow(_ page: NativePage, arguments: [String: JSONValue]) throws -> NativePage {
        let bytes = Array(page.text.utf8)
        let offset: Int = if case .int(let n)? = arguments["__sense_text_offset"] { Int(exactly: n) ?? -1 } else { 0 }
        guard offset >= 0, offset <= bytes.count,
              offset == bytes.count || bytes[offset] & 0xc0 != 0x80 else {
            throw SenseFailure(code: "invalid_address", message: "The native page cursor is invalid.")
        }
        let preceding = String(decoding: bytes[..<offset], as: UTF8.self).split(separator: "\n")
        let currentSection = preceding.last { $0.hasPrefix("## ") || $0.hasPrefix("### ") }
            .map { String($0.drop(while: { $0 == "#" || $0 == " " })) }
        let startsSection = String(decoding: bytes[offset...], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("##")
        var prefix = ""
        if offset > 0 {
            prefix = SenseScreenThings.accessibilityReadLine + "\n"
            if let currentSection, !startsSection { prefix += "## \(currentSection) (continued)\n" }
        }
        guard prefix.utf8.count < NativePage.maximumTextBytes else {
            throw SenseFailure(code: "bad_output", message: "The screen section heading exceeds the native page budget.")
        }
        let positions = page.things.compactMap { thing -> (thing: NativeThing, start: Int, end: Int, line: Int)? in
            guard let range = page.text.range(of: "[" + SenseScreenThings.printed(thing.address) + "]") else { return nil }
            let start = page.text.utf8.distance(from: page.text.utf8.startIndex, to: range.lowerBound)
            let end = page.text.utf8.distance(from: page.text.utf8.startIndex, to: range.upperBound)
            let line = bytes[..<start].lastIndex(of: 10).map { $0 + 1 } ?? 0
            return (thing, start, end, line)
        }.sorted { $0.start < $1.start }
        var end = min(bytes.count, offset + NativePage.maximumTextBytes - prefix.utf8.count)
        while end < bytes.count, bytes[end] & 0xc0 == 0x80 { end -= 1 }
        let pending = positions.filter { $0.start >= offset }
        if pending.count > 80 { end = min(end, max(offset, pending[80].line)) }
        // Prefer whole lines but permit progress through paragraphs longer than the page budget.
        if end < bytes.count, let newline = bytes[offset..<end].lastIndex(of: 10), newline > offset {
            end = newline + 1
        }
        if let splitAddress = positions.first(where: { $0.start < end && $0.end > end }) { end = splitAddress.start }
        guard end > offset || offset == bytes.count else {
            throw SenseFailure(code: "bad_output", message: "A screen address exceeds the native page budget.")
        }
        var result = page
        result.text = prefix + String(decoding: bytes[offset..<end], as: UTF8.self)
        result.things = positions.filter { $0.start >= offset && $0.end <= end }.map(\.thing)
        result.folded = []
        result.more = nil
        if end < bytes.count {
            let remaining = String(decoding: bytes[end...], as: UTF8.self)
            let sections = remaining.split(separator: "\n").filter { $0.hasPrefix("## ") || $0.hasPrefix("### ") }
                .map { String($0.drop(while: { $0 == "#" || $0 == " " })) }
            result.folded = Array(NSOrderedSet(array: sections).array.compactMap { $0 as? String })
            let servedSection = String(decoding: bytes[..<end], as: UTF8.self).split(separator: "\n")
                .last { $0.hasPrefix("## ") || $0.hasPrefix("### ") }
                .map { String($0.drop(while: { $0 == "#" || $0 == " " })) }
            if let servedSection, !remaining.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("##") {
                result.folded.insert(servedSection + " (continued)", at: 0)
            }
            if result.folded.isEmpty { result.folded = ["Page content continued"] }
            // Only frozen identity and reading position belong to continuation args; session, transport and display metadata do not.
            var next: [String: JSONValue] = [:]
            guard case .object(let identity) = try JSONValue.parse(Data(page.address.utf8)),
                  case .string(let frame)? = identity["__sense_screen_frame"] else {
                throw SenseFailure(code: "bad_output", message: "The native screen snapshot has no continuation identity.")
            }
            next["__sense_screen_frame"] = .string(frame)
            // The app this frame was read from, not a second frontmost lookup that may have moved since (loginwindow).
            // The page is that app's too, so its Or line names it.
            if case .string(let read)? = identity["app"] { next["app"] = .string(read); result.corner = .app(bundleID: read) }
            else if case .app(let bundle) = page.corner { next["app"] = .string(bundle) }
            next["__sense_text_offset"] = .int(Int64(end))
            next.removeValue(forKey: "__sense_thing_offset")
            result.more = try JSONValue.object(next).serialize(pretty: false)
        }
        return result
    }
}
