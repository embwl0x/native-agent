import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ResultReading+Passages.swift` | Source passages in a delivered call, including sections, previews, selections, search hits and raw pages of a retained result |

extension ResultReading {
    struct Passage: Codable, Sendable {
        enum Source: Codable, Sendable {
            case dispatch(String)
            case retained(String)
            case text(String)
        }

        let source: Source
        let path: Path
        let start: Int
        let count: Int
        let digest: String
        let step: Path

        init(_ text: String, at path: Path, in body: JSONValue?, source: Source?, page: Path = []) {
            step = page + (path.first == .string("receipts") ? Array(path.prefix(2)) : [])
            self.path = path
            count = text.utf8.count
            digest = SHA256Hex.of(utf8: text)
            if let source, let full = body.flatMap({ ResultReading.at(path, in: $0)?.stringValue }),
               let range = Data(full.utf8).range(of: Data(text.utf8)) {
                self.source = source
                start = range.lowerBound
            } else {
                self.source = .text(text)
                start = 0
            }
        }

        func words(in body: JSONValue?) -> String? {
            let full: String
            if case .text(let text) = source { full = text }
            else if let body, let text = ResultReading.at(path, in: body)?.stringValue { full = text }
            else { return nil }
            guard start >= 0, count > 0, start <= full.utf8.count, count <= full.utf8.count - start else { return nil }
            let text = String(decoding: full.utf8.dropFirst(start).prefix(count), as: UTF8.self)
            return SHA256Hex.of(utf8: text) == digest ? text : nil
        }
    }

    struct Read: Codable, Sendable {
        let call: String
        let epoch: String?
        var passages: [Passage] = []
        var missing = false
    }

    static func at(_ path: Path, in value: JSONValue) -> JSONValue? {
        var node = value
        for key in path {
            if case .int(let n) = key, let index = Int(exactly: n), let rows = node.arrayValue, rows.indices.contains(index) {
                node = rows[index]
            } else if let name = key.scalarText, let child = node.objectValue?[name] {
                node = child
            } else { return nil }
        }
        return node
    }

    var dispatchID: String? { call.result.objectValue?["dispatch_receipt_id"]?.stringValue }

    func read(_ sources: Sources, turn: Turn, dispatches: [String: JSONValue]) async -> Read {
        var read = Read(call: call.id ?? "", epoch: turn[MindStream.ThoughtRun.self]?.mindEpoch.map { String($0) })
        if shown.objectValue?["provider_projection"] == .string("bounded_tool_result") {
            if !sources.words.isEmpty { await Self.page(shown, turn: turn, into: &read) }
            return read
        }
        if case .string = shown, call.result.objectValue != nil {
            read.missing = true
            return read
        }
        let body = dispatchID.flatMap { dispatches[$0] }
        for path in sources.words {
            guard let text = Self.at(path, in: shown)?.nonemptyString else { continue }
            read.passages.append(Passage(text, at: path, in: body, source: dispatchID.map(Passage.Source.dispatch)))
        }
        for path in sources.pages {
            guard let page = Self.at(path, in: shown) else { read.missing = true; continue }
            await Self.page(page, at: path, turn: turn, into: &read)
        }
        return read
    }

    private static func page(_ page: JSONValue, at location: Path = [], turn: Turn, into read: inout Read) async {
        guard let fields = page.objectValue, pageFields.contains(where: { fields[$0] != nil }) else { return }
        guard let handle = fields["result_handle"]?.stringValue, let source = await ProviderToolResultRecoveryStore.shared.source(handle, turn: turn) else {
            read.missing = true
            return
        }
        let paths = Set(source.paths)
        guard !paths.isEmpty else { return }
        var slices: [Path: [String]] = [:]
        func take(_ path: Path, _ text: String?) {
            guard paths.contains(path), let text, !text.isEmpty else { return }
            slices[path, default: []].append(text)
        }
        for row in JSONValue.objectArray(fields["sections"]) {
            guard let prefix = row["path"]?.arrayValue, let value = row["value"] else { continue }
            if paths.contains(prefix) {
                take(prefix, value.stringValue)
            } else if value.arrayValue != nil || value.objectValue != nil {
                for path in source.paths where path.starts(with: prefix) {
                    take(path, at(Array(path.dropFirst(prefix.count)), in: value)?.stringValue)
                }
            }
        }
        for (path, parts) in slices where parts.count > 1 {
            slices[path] = [parts.joined()]
        }
        for row in JSONValue.objectArray(fields["matches"]) {
            guard let path = row["path"]?.arrayValue else { continue }
            if !paths.contains(path), let shown = row["text"]?.stringValue?.replacingOccurrences(of: "\\/", with: "/") {
                for leaf in source.paths where leaf.starts(with: path) {
                    guard let full = at(leaf, in: source.body)?.stringValue,
                          let literal = try? JSONValue.string(full).serialize(pretty: false).replacingOccurrences(of: "\\/", with: "/"),
                          shown.contains(literal) else { continue }
                    take(leaf, full)
                }
            }
            for key in ["before", "text", "after"] { take(path, row[key]?.stringValue) }
        }
        for row in JSONValue.objectArray(fields["text_previews"]) {
            guard let path = row["path"]?.arrayValue else { continue }
            take(path, row["head"]?.stringValue)
            take(path, row["tail"]?.stringValue)
        }
        for path in source.paths {
            guard let full = at(path, in: source.body)?.stringValue else { read.missing = true; continue }
            if let selected = fields["selected"] {
                let direct = at(path, in: selected)
                let folded = path.first == .string("result") ? at(Array(path.dropFirst()), in: selected) : nil
                take(path, (direct ?? folded)?.stringValue)
            }
            if fields["retention_reason"] == .string("web_opening") { take(path, at(path, in: page)?.stringValue) }
            if path.count >= 3, path[0] == .string("receipts"), let n = path[1].exactIntegerValue,
               let steps = fields["steps"]?.arrayValue, steps.indices.contains(n), let row = steps[n].objectValue {
                for key in ["summary", "first_item"] {
                    guard let text = row[key]?.stringValue else { continue }
                    let quote = text.hasSuffix("…") ? String(text.dropLast()) : text
                    if full.hasPrefix(quote) { take(path, quote) }
                }
            }
            if fields["unit"] == .string("bytes"), let offset = fields["offset"]?.exactIntegerValue,
               let raw = fields["content"]?.stringValue {
                take(path, rawSlice(full, in: source.raw, offset: offset, content: raw))
            }
            guard let parts = slices[path] else { continue }
            var kept = Set<String>()
            for text in parts where kept.insert(text).inserted {
                read.passages.append(Passage(text, at: path, in: source.body, source: .retained(handle), page: location))
            }
        }
    }

    private static func rawSlice(_ text: String, in body: Data, offset: Int, content: String) -> String? {
        guard offset >= 0, offset <= body.count, content.utf8.count <= body.count - offset,
              let literal = try? JSONValue.string(text).serialize(pretty: false) else { return nil }
        let page = offset..<(offset + content.utf8.count)
        let search = max(0, offset - literal.utf8.count + 1)..<min(body.count, page.upperBound + literal.utf8.count)
        guard let range = body.range(of: Data(literal.utf8), in: search), page.overlaps(range),
              body[page].elementsEqual(content.utf8) else { return nil }
        var cursor = range.lowerBound + 1, visible = ""
        for scalar in text.unicodeScalars {
            let end = cursor + scalar.jsonTextBytes
            if cursor >= page.lowerBound && end <= page.upperBound { visible.unicodeScalars.append(scalar) }
            cursor = end
            if cursor >= page.upperBound { break }
        }
        return visible
    }
}
