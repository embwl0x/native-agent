import Foundation
// Blueprint: | `WhoseWords.swift` | `WhoseWords`: whose words an answer holds, declared with the action: the app's own facts, a command's output, or someone else's with who and where; an undeclared answer is someone else's |

public enum WhoseWords: Sendable, Equatable {
    case own
    case output(of: [String])
    case others(String, at: [String] = [])

    public static let page = Self.others("page", at: ["final_url", "url"])
    public static let file = Self.others("file", at: ["path", "file"])
    public static let app = Self.others("app", at: ["app", "bundle_id"])
    public static let undeclared = Self.others(unnamed)

    public static let key = "whose"
    public static let sightKey = "sight"
    public static let notRecorded = "not recorded"
    package static let command = "command output"
    package static let unnamed = "an unnamed source"
    private static let labelLimit = 80, shownAtOnce = 6

    package static func named(_ kind: String, _ place: String) -> String {
        let host = place.contains("://") ? URL(string: place)?.host : nil
        let short = host ?? (place.contains("/") ? URL(fileURLWithPath: place).lastPathComponent
            : kind == "app" ? place.split(separator: ".").last.map(String.init) ?? place : place)
        return line(kind + " " + short)
    }

    package static func line(_ text: String) -> String {
        String(text.split { $0.isWhitespace || $0.isNewline }.joined(separator: " ").prefix(labelLimit))
    }

    package static func shown(_ labels: [String], limit: Int = shownAtOnce) -> [String] {
        labels.count <= limit ? labels : labels.suffix(limit - 1) + ["\(labels.count - limit + 1) more"]
    }
}
