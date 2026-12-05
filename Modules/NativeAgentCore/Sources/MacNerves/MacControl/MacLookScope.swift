import Foundation
// Blueprint: | `MacLookScope.swift` | Mac look scope and parser |

public enum MacLookScope: String, Sendable, Equatable, CaseIterable {
    /// Prefer page scope so browser chrome cannot consume the page's walk budget.
    case page
    case chrome
    case both

    public static func parse(_ raw: String?) -> MacLookScope? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return .page }
        return MacLookScope(rawValue: raw)
    }
}
