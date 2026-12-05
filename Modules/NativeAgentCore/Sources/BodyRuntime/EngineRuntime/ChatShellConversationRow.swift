import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ChatShellConversationRow.swift` | Project conversation titles, previews, sorting and room classification |

public enum ChatShellConversationRow {
    public static func contact(for session: NativeAgentShared.ChatSession, doors: @autoclosure () -> [AgentContactRow]) -> AgentContactRow? {
        guard SessionConversation.kind(session) == .agent else { return nil }
        return doors().first { row in row.contact.map { session.id.hasPrefix(ContactThread.prefix(owner: $0.id)) } == true }
    }

    public static let bridgePrefix = BridgeRoutingPrefix.prefix
    public static let titleLimit = 30

    public static func isWorking(_ session: NativeAgentShared.ChatSession) -> Bool {
        !SessionConversation.kind(session).isPersonConversation
    }

    /// Recorded origin decides bridge routing; typed routing prefixes cannot establish provenance.
    public static func isBridgeRouted(_ origin: ChatMessageOriginMetadata?) -> Bool {
        guard let surface = origin?.surface?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(), !surface.isEmpty
        else { return false }
        return surface == "bridge" || surface.hasSuffix("-bridge")
    }

    public static func hasBridgePrefix(_ value: String?) -> Bool {
        guard let value else { return false }
        // Bound routing-prefix inspection to 96 characters to avoid copying streaming replies.
        return BridgeRoutingPrefix.hasGroup(value)
    }

    private static func bridgeGroup(_ trimmed: String) -> Substring? {
        BridgeRoutingPrefix.group(trimmed)
    }

    public static func stripBridgePrefix(_ text: String) -> String {
        BridgeRoutingPrefix.stripping(text)
    }

    /// Cap the routing tag to alphanumerics so hostile payloads cannot inject control characters.
    public static func bridgeAgentTag(_ text: String) -> String? {
        // The 96-character head contains the full routing group without copying the whole message.
        let trimmed = BridgeRoutingPrefix.boundedHead(text)
        guard let group = bridgeGroup(trimmed) else { return nil }
        let close = trimmed.index(before: group.endIndex)
        let inside = trimmed[trimmed.index(trimmed.startIndex, offsetBy: bridgePrefix.count)..<close]
        let agent = inside.split(separator: ",").first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if agent.lowercased() == "install_app.sh" { return "Install script" }
        let safe = agent.filter { $0.isLetter || $0.isNumber }
        guard !safe.isEmpty, safe.count <= 24 else { return nil }
        return safe.prefix(1).uppercased() + safe.dropFirst()
    }

    public static func isMachineTitle(_ title: String, session: NativeAgentShared.ChatSession) -> Bool {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value == NativeAgentShared.ChatSession.placeholderTitle { return true }
        // Recovery labels are not user titles.
        if value == "Recovered Chat" { return true }
        if session.source == "ios", value == "iOS chat \(session.id.prefix(8))" { return true }
        let key = (session.sourceKey ?? "").split(separator: ":")
        if session.source == "telegram", key.first == "telegram", key.count == 2 || key.count == 3 {
            let generated = "Telegram \(key[1])" + (key.count == 3 ? " topic \(key[2])" : "")
            return value == generated
        }
        if session.source == "slack", key.count >= 3 {
            if (key[0] == "conversation" || key[0] == "thread"), key[2].hasPrefix("D"),
               value.hasPrefix("Slack DM "), !value.dropFirst("Slack DM ".count).isEmpty { return true }
            if key[0] == "thread" { return value == "Slack Thread \(key[2])" }
            if key[0] == "conversation" {
                return value == "Slack \(key[2])" || value == "Slack MPIM \(key[2])"
            }
        }
        return false
    }

    private static let codexTitleRegex: NSRegularExpression = {
        let pattern = #"^Codex (replied to (your message|\d+ queued messages)|"#
            + #"(wakeup failed|turn stalled|wakeup produced no reply)( for \d+ queued messages)?)\.(\s|$)"#
        do { return try NSRegularExpression(pattern: pattern) }
        catch { preconditionFailure("Invalid Codex title pattern: \(error)") }
    }()

    public static func titleSource(for session: NativeAgentShared.ChatSession, openingLine: String?) -> (text: String, automated: Bool) {
        let stored=stripBridgePrefix(session.title), opening=stripBridgePrefix(openingLine ?? "")
        let candidate = !isMachineTitle(stored,session:session) ? stored : opening
        if candidate.isEmpty { return ("New conversation",false) }
        let text=candidate.trimmingCharacters(in:.whitespacesAndNewlines)
        // Recorded machine envelopes classify identity; editable titles cannot rename that source.
        let automated = text.hasPrefix("[Woken by ") || text.hasPrefix("Current standing instructions for ")
            || (text.hasPrefix("Codex ") && codexTitleRegex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil)
        return automated ? (text,true) : (clamp(plainText(candidate)),false)
    }

    public static func preview(for session: NativeAgentShared.ChatSession) -> String {
        plainText(stripBridgePrefix(session.lastMessagePreview ?? ""))
    }

    static func listPreview(_ said: String, title: String) -> String {
        let repeats = title.hasSuffix("…")
            ? title.count > 1 && said.hasPrefix(title.dropLast())
            : said == title
        if repeats { return "" }
        return clamp(said, limit: previewLimit)
    }
    public static let previewLimit = 26

    public static func plainText(_ value: String) -> String {
        var text = value.replacingOccurrences(of: "\n", with: " ")
        while text.hasPrefix("["), let close = text.firstIndex(of: "]"),
              text.distance(from: text.startIndex, to: close) <= 40 {
            text = String(text[text.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        }
        if text.localizedCaseInsensitiveContains("transcript"),
           let range = text.range(of: #"^\W*transcript\W*"#, options: [.regularExpression, .caseInsensitive]) {
            text = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        for marker in ["```", "**", "__", "~~", "`", "*"] {
            text = text.replacingOccurrences(of: marker, with: "")
        }
        var trimmed = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = trimmed.first, first == "#" || first == ">" || first == "-" {
            trimmed = trimmed.dropFirst()
            while trimmed.first == " " { trimmed = trimmed.dropFirst() }
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func surface(for session: NativeAgentShared.ChatSession) -> String {
        if isWorking(session) { return "Connected agent" }
        switch session.source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "telegram": return "Telegram"
        case "ios": return "iPhone"
        case "slack": return "Slack"
        case "agent-bridge": return "Connected agent"
        case "app": return "Mac"
        case nil, "": return "Origin unavailable"
        default: return "External source"
        }
    }

    static func clamp(_ value: String, limit: Int = titleLimit) -> String {
        let flat = value.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        // Inspect one extra character to preserve word boundaries when clipping.
        let window = flat.prefix(limit + 1)
        let head: Substring
        if let space = window.lastIndex(of: " ") {
            head = window[..<space]
        } else {
            head = flat.prefix(limit)
        }
        let word = head.trimmingCharacters(in: .whitespaces)
        return String((word.isEmpty ? String(flat.prefix(limit)) : word).trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?—-"))) + "…"
    }
}

extension ChatShellConversationRow {
    static func isAgentOwn(_ session: NativeAgentShared.ChatSession, reading: [String: ChatShellOpeningLine.OpeningLine]) -> Bool {
        guard let opening = reading[session.id], opening.revision == ChatShellOpeningLine.revision(for: session),
              opening.issue == nil,
              isMachineTitle(stripBridgePrefix(session.title), session: session),
              (session.messageCount ?? 0) > 0 else { return false }
        return opening.line == nil
    }
}

extension ChatShellConversationRow {
    private static let titleScalarLimit = 48
    private static let titleInputScalarLimit = 512

    public static func faceTitle(_ raw: String) -> String {
        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(titleScalarLimit)
        var pendingSpace = false
        var truncated = false

        var examinedScalars = 0
        for scalar in raw.unicodeScalars {
            guard examinedScalars < titleInputScalarLimit else {
                truncated = true
                break
            }
            examinedScalars += 1
            if CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.newlines.contains(scalar)
                || scalar.properties.generalCategory == .format {
                continue
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                pendingSpace = !scalars.isEmpty
                continue
            }
            // Require a visible base before combining marks so labels cannot appear blank or misleading.
            if scalars.isEmpty, isCombiningMark(scalar) {
                continue
            }
            if pendingSpace {
                // Reserve space for the collapsed space and visible scalar; never leave a trailing space before truncation.
                guard scalars.count + 1 < titleScalarLimit else {
                    truncated = true
                    break
                }
                scalars.append(" ")
                pendingSpace = false
            }
            guard scalars.count < titleScalarLimit else {
                truncated = true
                break
            }
            scalars.append(scalar)
        }

        guard !scalars.isEmpty else { return "Title contains no displayable text" }
        if truncated {
            let ellipsis: Unicode.Scalar = "…"
            if scalars.count == titleScalarLimit {
                scalars[scalars.index(before: scalars.endIndex)] = ellipsis
            } else {
                scalars.append(ellipsis)
            }
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        default:
            return false
        }
    }
}
