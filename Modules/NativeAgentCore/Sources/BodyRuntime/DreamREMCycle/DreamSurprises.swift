import Foundation
// Blueprint: | `DreamSurprises.swift` | Project counted surprise evidence for the dream: each entry one `- ` line, a heading unbulleted |

enum DreamSurprises {
    static let entryPrefix = "- "

    static func block(sections: [(heading: String?, lines: [String])]) -> String {
        let present = sections.filter { !$0.lines.isEmpty }
        guard !present.isEmpty else { return "" }
        let allowance = (2_400 - present.count) / present.count
        return present.map { section in
            var left = allowance
            let head = section.heading.map { flat($0) + "\n" } ?? ""
            left -= head.count
            return head + section.lines.compactMap { line -> String? in
                let entry = flat(line)
                guard !entry.isEmpty, left > 4 else { return nil }
                let clipped = entry.count <= min(220, left - 3)
                    ? entry : String(entry.prefix(min(219, left - 4))) + "…"
                let rendered = entryPrefix + clipped + "\n"
                left -= rendered.count
                return rendered
            }.joined()
        }.joined(separator: "\n")
    }

    static func entries(in block: String) -> Set<String> {
        Set(block.split(separator: "\n").compactMap { line in
            line.hasPrefix(entryPrefix) ? String(line.dropFirst(entryPrefix.count)) : nil
        })
    }

    private static func flat(_ text: String) -> String {
        DreamPart.redact(text).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
