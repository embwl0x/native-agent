import Foundation
// Blueprint: | `DreamSurprises.swift` | Project counted surprise evidence for the dream |

enum DreamSurprises {
    static func block(sections: [[String]]) -> String {
        let present = sections.filter { !$0.isEmpty }
        guard !present.isEmpty else { return "" }
        // Leave room for the prompt-owned header within the 2,500-character block.
        let allowance = (2_400 - present.count) / present.count
        return present.map { lines in
            var left = allowance
            return lines.compactMap { line -> String? in
                let flat = DreamPart.redact(line).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                guard !flat.isEmpty, left > 4 else { return nil }
                let clipped = flat.count <= min(220, left - 3)
                    ? flat : String(flat.prefix(min(219, left - 4))) + "…"
                let rendered = "- \(clipped)\n"
                left -= rendered.count
                return rendered
            }.joined()
        }.joined(separator: "\n")
    }
}
