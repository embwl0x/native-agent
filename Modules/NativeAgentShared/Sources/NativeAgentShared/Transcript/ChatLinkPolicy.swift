import Foundation
// Blueprint: | `ChatLinkPolicy.swift` | Allowed link schemes, stripping untrusted links, and where a link goes in a few letters when its own words do not say it, read from the parsed address: the host first and never cut from its end, http named, no user name or password, the path cut when it is long |

public enum ChatLinkPolicy {
    public static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return allowedSchemes.contains(scheme)
    }

    public static func address(_ link: Any, saidAs words: String, within room: Int = 48) -> String? {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)), isAllowed(url),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        func closed(_ text: String) -> String { text.hasSuffix("/") ? String(text.dropLast()) : text }
        let named = url.scheme?.lowercased() == "http" ? "http://" : ""
        let host = parts.encodedHost.flatMap { $0.isEmpty ? nil : $0 }
        let place = named + (host.map { $0 + (parts.port.map { ":\($0)" } ?? "") } ?? parts.percentEncodedPath)
        let address = closed(place + (host == nil ? "" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
            + (parts.percentEncodedFragment.map { "#" + $0 } ?? ""))
        let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let opening = ["https://", "mailto:"].first { said.lowercased().hasPrefix($0) }
        guard address != closed(String(said.dropFirst(opening?.count ?? 0))) else { return nil }
        if place.count > room { return named + "…" + String(place.suffix(room - named.count - 1)) }
        return address.count > room ? String(address.prefix(max(place.count, room - 1))) + "…" : address
    }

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
