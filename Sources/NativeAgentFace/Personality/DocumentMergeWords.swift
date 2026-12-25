import SwiftUI
// Blueprint: | `DocumentMergeWords.swift` | One side's words for a passage of a document changed on both sides, with the words that came lit and the words that went struck through |

struct DocumentMergeWords: View {
    let words: String
    let before: String

    var body: some View {
        Text(words.isEmpty ? AttributedString("This passage was taken out.") : Self.marked(words, from: before))
            .font(ShellType.label)
            .foregroundStyle(words.isEmpty ? ShellInk.quiet : ShellInk.text)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func marked(_ words: String, from before: String) -> AttributedString {
        let now = pieces(words.trimmingCharacters(in: .newlines)), was = pieces(before.trimmingCharacters(in: .newlines))
        guard !was.isEmpty, now.count + was.count < 4000 else { return AttributedString(now.joined()) }
        var came: Set<Int> = [], went: Set<Int> = []
        for change in now.difference(from: was) {
            switch change {
            case .insert(let offset, _, _): came.insert(offset)
            case .remove(let offset, _, _): went.insert(offset)
            }
        }
        var marked = AttributedString(), old = 0
        func passed() {
            while went.contains(old) {
                var gone = AttributedString(was[old])
                gone.strikethroughStyle = Text.LineStyle.single
                gone.foregroundColor = NativeAgentShell.tertiary
                marked += gone
                old += 1
            }
        }
        for (at, piece) in now.enumerated() {
            passed()
            var next = AttributedString(piece)
            if came.contains(at) { next.backgroundColor = Color.primary.opacity(0.14) } else { old += 1 }
            marked += next
        }
        passed()
        return marked
    }

    private static func pieces(_ text: String) -> [String] {
        var pieces: [String] = [], blank: Bool?
        for character in text {
            if blank == character.isWhitespace { pieces[pieces.count - 1].append(character) } else { pieces.append(String(character)) }
            blank = character.isWhitespace
        }
        return pieces
    }
}
