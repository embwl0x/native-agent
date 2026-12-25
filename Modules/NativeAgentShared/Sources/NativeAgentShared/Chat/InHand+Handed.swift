import Foundation
// Blueprint: | `InHand+Handed.swift` | `InHand.Part`: one thing a message hands over that its sender did not write there and then, with what it is and whose words it is; `InHand.handed` makes one thing in hand of all of them, every line of theirs marked so none can pass for a heading |

extension InHand {
    public struct Part: Hashable, Sendable {
        public var what: String
        public var writer: String
        public var words: String

        public init(what: String, writer: String, words: String) {
            self.what = what
            self.writer = writer
            self.words = words
        }

        fileprivate var laid: String {
            ([what + ", written by " + writer + ":"]
                + words.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { "> " + $0 }).joined(separator: "\n")
        }
    }

    public static func handed(_ parts: [Part], in app: String) -> InHand? {
        guard let first = parts.first else { return nil }
        return InHand(.message, line: line(first.writer + ": " + first.words), message: "",
                      words: parts.map(\.laid).joined(separator: "\n\n"), from: Source(app: app))
    }

    public static func writer(_ name: String?) -> String? {
        let named = (name ?? "").split { $0.isWhitespace || $0.isNewline }.joined(separator: " ")
        return named.isEmpty ? nil : String(named.prefix(120))
    }
}
