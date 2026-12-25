import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `NativeContextProjectionText.swift` | Normalize projection text, dates and trigger tokens |

package enum NativeContextProjectionText {
    static func requiredDate(_ raw: String?, owner: String) throws -> Date {
        guard let date = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(raw) else {
            throw ContextFlowStoreError.malformedStoredValue("\(owner): required source date is unavailable or invalid")
        }
        return date
    }

    package static func clean(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func containsDisallowedControl(_ value: String) -> Bool {
        value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t"
        }
    }

    static func permitsPointer(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 512 && !containsDisallowedControl(text)
            && !ContextSecretContentPolicy.containsSecretLikeContent(text)
    }

    static func pointers<Row>(_ rows: [Row], body: (Row) -> String) -> [(row: Row, text: String)] {
        rows.compactMap { row in
            let text = body(row)
            return permitsPointer(text) ? (row, text) : nil
        }
    }

    static func triggers(_ text: String) -> [String] {
        var seen = Set<String>()
        return RecallLexicalNormalization.words(text.lowercased()).filter { $0.utf8.count >= 2 && seen.insert($0).inserted }
            .prefix(12).map { TextClipping.prefix($0, to: 64) }
    }
}
