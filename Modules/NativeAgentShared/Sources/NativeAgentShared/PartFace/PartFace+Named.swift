import Foundation
// Blueprint: | `PartFace+Named.swift` | A run of a face's words with a name of its own, where it stands in the plain words (`Named`): read once out of the link that named it (`[the spike](about:spike)`), found again in a text's range, and carried along when those words are drawn on one line, broken into lines or cut; and the names a markdown document's own links give |

extension PartFace {
    public struct Named: Codable, Sendable, Equatable {
        public let field: String
        public let at: Int
        public let length: Int
        public let about: String

        var range: NSRange { NSRange(location: at, length: length) }

        static func runs(_ named: [Named]?, _ field: String, in text: String) -> [Named] {
            guard let named, !named.isEmpty else { return [] }
            let count = text.utf16.count
            return named.filter { $0.field == field && $0.at >= 0 && $0.length > 0 && $0.length <= count - $0.at }.sorted { $0.at < $1.at }
        }

        static func plain(_ text: String, _ field: String, into named: inout [Named]) -> String {
            var plain = "", rest = Substring(text), count = 0
            while let link = rest.range(of: About.opening) {
                guard let end = rest[link.upperBound...].firstIndex(of: ")"), let open = rest[..<link.lowerBound].lastIndex(of: "["),
                      let about = About.name(String(rest[link.upperBound..<end])) else {
                    let kept = rest[..<link.upperBound]
                    plain += kept
                    count += kept.utf16.count
                    rest = rest[link.upperBound...]
                    continue
                }
                let before = rest[..<open], words = rest[rest.index(after: open)..<link.lowerBound]
                plain += before
                count += before.utf16.count
                let length = words.utf16.count
                if length > 0 { named.append(Named(field: field, at: count, length: length, about: about)) }
                plain += words
                count += length
                rest = rest[rest.index(after: end)...]
            }
            return plain + rest
        }

        static func carried(_ named: [Named]?, _ field: String, from old: String, to new: String) -> [Named]? {
            let runs = Self.runs(named, field, in: old)
            guard !runs.isEmpty else { return nil }
            func blank(_ unit: UInt16) -> Bool { Unicode.Scalar(unit).map(CharacterSet.whitespacesAndNewlines.contains) ?? false }
            let from = Array(old.utf16), to = Array(new.utf16)
            var places: [Int?] = Array(repeating: nil, count: from.count), next = 0
            for (index, unit) in from.enumerated() where !blank(unit) {
                while next < to.count, to[next] != unit, blank(to[next]) || added.contains(to[next]) { next += 1 }
                guard next < to.count, to[next] == unit else { break }
                places[index] = next
                next += 1
            }
            let carried = runs.compactMap { run -> Named? in
                let held = places[run.at..<(run.at + run.length)].compactMap(\.self)
                guard let first = held.first, let last = held.last else { return nil }
                return Named(field: field, at: first, length: last + 1 - first, about: run.about)
            }
            return carried.isEmpty ? nil : carried
        }

        private static let added = Set("\u{00B7}\u{2026}".utf16)

        static func lined(_ text: String, _ named: [Named]?, _ field: String) -> (words: String, named: [Named]?) {
            let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .joined(separator: " \u{00B7} ")
            return (words: line, named: carried(named, field, from: text, to: line))
        }

        static func names(in markdown: String) -> [String] {
            guard markdown.contains(About.opening),
                  let parsed = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full, failurePolicy: .throwError)) else { return [] }
            var names: [String] = [], last: URL?
            for run in parsed.runs {
                if let link = run.link, link != last, let name = About.name(of: link) { names.append(name) }
                last = run.link
            }
            return names
        }
    }

    public static func plain(_ text: String) -> String {
        var named: [Named] = []
        return Named.plain(text, "", into: &named)
    }
}
