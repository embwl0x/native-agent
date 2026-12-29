import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ChatShellConversationRow.swift` | Choose conversation titles, classify automated openings and prepare previews |

public enum ChatShellConversationRow {
    public static func contact(for session: NativeAgentShared.ChatSession, doors: @autoclosure () -> [AgentContactRow]) -> AgentContactRow? {
        guard SessionConversation.kind(session) == .agent else { return nil }
        return doors().first { row in row.contact.map { session.id.hasPrefix(ContactThread.prefix(owner: $0.id)) } == true }
    }

    public static let titleLimit = 30

    public static func isWorking(_ session: NativeAgentShared.ChatSession) -> Bool {
        !SessionConversation.kind(session).isPersonConversation
    }

    public static func isBridgeRouted(_ origin: ChatMessageOriginMetadata?) -> Bool {
        guard let surface = origin?.surface?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(), !surface.isEmpty
        else { return false }
        return surface == "bridge" || surface.hasSuffix("-bridge")
    }

    public static func hasBridgePrefix(_ value: String?) -> Bool {
        guard let value else { return false }
        return BridgeRoutingPrefix.hasGroup(value)
    }

    public static func stripBridgePrefix(_ text: String) -> String {
        BridgeRoutingPrefix.stripping(text)
    }

    public static func bridgeAgentTag(_ text: String) -> String? {
        guard let name = BridgeRoutingPrefix.displayedName(in: text) else { return nil }
        let agent = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if agent.lowercased() == "install_app.sh" { return "Install script" }
        let safe = agent.filter { $0.isLetter || $0.isNumber }
        guard !safe.isEmpty, safe.count <= 24 else { return nil }
        return safe.prefix(1).uppercased() + safe.dropFirst()
    }

    public static func isMachineTitle(_ title: String, session: NativeAgentShared.ChatSession) -> Bool {
        guard session.titleFollows != false else { return false }
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value == NativeAgentShared.ChatSession.placeholderTitle { return true }
        if value == "Recovered Chat" || WordlessMessage.isStandIn(value) { return true }
        if session.source == "ios", value == "iOS chat \(session.id.prefix(8))" { return true }
        switch session.source {
        case "telegram": return TelegramSessionStore.isGeneratedTitle(value, sourceKey: session.sourceKey)
        case "slack": return SlackSessionStore.isGeneratedTitle(value, sourceKey: session.sourceKey)
        default: return false
        }
    }

    private static let codexTitleRegex: NSRegularExpression = {
        let pattern = #"^Codex (replied to (your message|\d+ queued messages)|"#
            + #"(wakeup failed|turn stalled|wakeup produced no reply)( for \d+ queued messages)?)\.(\s|$)"#
        do { return try NSRegularExpression(pattern: pattern) }
        catch { preconditionFailure("Invalid Codex title pattern: \(error)") }
    }()

    struct TitleSource {
        let text: String
        var automated: Automation?

        enum Automation {
            case wake(String), codex, standing(String)

            func input(key: String, opening: String) -> JSONValue {
                var fields: [String: JSONValue] = ["key": .string(key), "opening": .string(opening)]
                switch self {
                case .wake(let reason): fields["wake"] = .string(reason)
                case .codex: fields["codex"] = .bool(true)
                case .standing(let name): fields["helper"] = .string(name)
                }
                return .object(fields)
            }
        }
    }

    static func titleSource(for session: ChatSession, openingLine: String?) -> TitleSource {
        guard session.titleFollows != false else { return TitleSource(text: session.title) }
        let stored = stripBridgePrefix(session.title)
        let text = isMachineTitle(stored, session: session) ? stripBridgePrefix(openingLine ?? "") : stored
        if text.isEmpty { return TitleSource(text: "New conversation") }
        let wake = "[Woken by ", standing = "Current standing instructions for "
        if text.hasPrefix(wake) {
            return TitleSource(text: text, automated: .wake(String(text.dropFirst(wake.count))))
        }
        if text.hasPrefix(standing) {
            let name = text.dropFirst(standing.count).prefix { $0 != ":" && !$0.isNewline }
            return TitleSource(text: text, automated: .standing(name.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if text.hasPrefix("Codex "), codexTitleRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return TitleSource(text: text, automated: .codex)
        }
        return TitleSource(text: clamp(plainText(text)))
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
        if text.hasPrefix("|") {
            text = text.replacingOccurrences(of: #"\|[\s:|-]*-[\s:|-]*\|"#, with: "|", options: .regularExpression)
                .split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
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
        guard limit > 0 else { return "" }
        guard flat.count > limit else { return flat }
        let word = TextBoundary.words(flat.prefix(limit - 1))
        return word.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?—-")) + "…"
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
            if scalars.isEmpty, isCombiningMark(scalar) {
                continue
            }
            if pendingSpace {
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
