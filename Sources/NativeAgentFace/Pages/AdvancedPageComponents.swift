import Foundation
// Blueprint: | `AdvancedPageComponents.swift` | `PageReadStatus`, a page's read in the shared `ShellLoadingState`, and checked display words for item status |

typealias PageReadStatus = ShellLoadingState

enum AdvancedStatusWords {
    static func label(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = known[trimmed.lowercased()] { return known }
        let spaced = trimmed
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        guard let first = spaced.first, first.isLowercase else { return spaced }
        return first.uppercased() + spaced.dropFirst()
    }

    private static let known: [String: String] = [
        "ok": "OK",
        "warn": "Warning",
        "fail": "Failed",
        "info": "Working",
    ]
}
