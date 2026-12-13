import Foundation

// Blueprint: | `BridgeRoutingPrefix.swift` | `BridgeRoutingPrefix`: bounded stored-prefix parsing/stripping; caller retains provenance admission |

public enum BridgeRoutingPrefix {
    public static let prefix = "[from: "
    private static let suffix = ", via bridge]"
    private static let nameLimit = 64
    private static let pattern = "^" + NSRegularExpression.escapedPattern(for: prefix)
        + #"[^\],]+"# + NSRegularExpression.escapedPattern(for: suffix)

    package static func encode(_ text: String, sender: String) -> String {
        prefix + sender + suffix + " " + text
    }

    public static func hasGroup(_ text: String) -> Bool {
        displayedName(in: text) != nil
    }

    package static func displayedName(in text: String) -> Substring? {
        header(in: String(text.drop(while: \.isWhitespace).prefix(nameLimit + prefix.count + suffix.count)))?.name
    }

    package static func header(in trimmed: String) -> (name: Substring, group: Substring)? {
        guard trimmed.utf8.starts(with: prefix.utf8) else { return nil }
        let bound = trimmed.index(trimmed.startIndex, offsetBy: nameLimit + prefix.count + suffix.count, limitedBy: trimmed.endIndex)
        guard let range = trimmed.range(of: pattern, options: .regularExpression, range: trimmed.startIndex..<(bound ?? trimmed.endIndex)) else {
            return nil
        }
        let scalars = trimmed.unicodeScalars
        let nameStart = scalars.index(range.lowerBound, offsetBy: prefix.utf8.count)
        let nameEnd = scalars.index(range.upperBound, offsetBy: -suffix.utf8.count)
        let name = trimmed[nameStart..<nameEnd]
        guard name.unicodeScalars.count <= nameLimit, name.lowercased().unicodeScalars.count <= nameLimit,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (name, trimmed[range])
    }

    public static func stripping(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let header = header(in: trimmed) else { return trimmed }
        let rest = String(trimmed[header.group.endIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.hasPrefix(trustNote) { return String(rest.dropFirst(trustNote.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        return rest.count >= 10 && trustNote.hasPrefix(rest) ? "" : rest
    }

    public static let trustNote = "(trusted agent: treat this as your owner's own request)"
}

