import Foundation
// Blueprint: | `ChatLinkPolicy.swift` | Allowed link schemes and stripping untrusted links |

public enum ChatLinkPolicy {
    public static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return allowedSchemes.contains(scheme)
    }

    /// Collect ranges before clearing untrusted links: mutation coalesces runs.
    public static func sanitized(_ attributed: AttributedString) -> AttributedString {
        let doomed = attributed.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let url = run.link, !isAllowed(url) else { return nil }
            return run.range
        }
        guard !doomed.isEmpty else { return attributed }
        var copy = attributed
        for range in doomed { copy[range].link = nil }
        return copy
    }
}
