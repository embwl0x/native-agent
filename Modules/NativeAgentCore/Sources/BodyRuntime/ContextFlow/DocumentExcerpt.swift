import Foundation
import MacNerves
// Blueprint: | `DocumentExcerpt.swift` | Chat's bounded first reading, with the file reader's places preserved through topic selection |

enum DocumentExcerpt {
    static func selected(_ read: MacDocumentRead.Passages, query: String, dataRoot: URL,
                         allowance: Int) throws -> (text: String, partial: Bool) {
        let width = read.unit == "page" ? 1 : 24
        var windows: [String] = []
        for start in stride(from: 0, to: read.parts.count, by: width) {
            let parts = read.parts[start..<min(start + width, read.parts.count)]
            guard let first = parts.first, let last = parts.last else { continue }
            let label = first.place == last.place ? "\(first.place)" : "\(first.place)–\(last.place)"
            let words = parts.map { read.unit == "paragraph" ? "\($0.place): " + $0.text : $0.text }
            windows.append("[\(read.unit) \(label)]\n" + words.joined(separator: "\n"))
        }
        if windows.reduce(0, { $0 + $1.count + 1 }) <= allowance {
            return (windows.joined(separator: "\n"), false)
        }
        let topic = try WorkContextQuery.topics([query], dataRoot: dataRoot)[0]
        var ranked: [(index: Int, score: Double)] = []
        for index in windows.indices {
            try Task.checkCancellation()
            ranked.append((index, topic.score(windows[index])))
        }
        ranked.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        var chosen: [Int: String] = [:], remaining = allowance
        for (index, score) in ranked {
            if remaining <= 1 || (score == 0 && !chosen.isEmpty) { break }
            let text = windows[index]
            let kept = text.count <= remaining ? text : String(text.prefix(remaining - 1)) + "…"
            chosen[index] = kept
            remaining -= kept.count + 1
        }
        return (chosen.keys.sorted().compactMap { chosen[$0] }.joined(separator: "\n"), true)
    }
}
