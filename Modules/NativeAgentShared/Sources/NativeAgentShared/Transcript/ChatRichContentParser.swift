import Foundation
// Blueprint: | `ChatRichContentParser.swift` | Checked fenced-code and inline Markdown grammar |

public enum ChatRichContentParser {
    public enum InlineOutcome: Sendable {
        case parsed(AttributedString)
        case failed(source: String, reason: String)

        public var presentation: AttributedString {
            switch self {
            case .parsed(let text): return text
            case .failed(let source, let reason):
                return AttributedString("Message formatting could not be read: \(reason)\n\nOriginal text:\n\(source)")
            }
        }
    }

    public static func inline(_ content: String, sourcePositions: Bool = false) -> InlineOutcome {
        do {
            let raw = try AttributedString(
                markdown: content,
                options: AttributedString.MarkdownParsingOptions(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .throwError,
                    appliesSourcePositionAttributes: sourcePositions)
            )
            return .parsed(ChatLinkPolicy.sanitized(raw))
        } catch {
            return .failed(source: content, reason: error.localizedDescription)
        }
    }

    public struct ProseRow: Equatable, Sendable {
        public var marker: String?
        public var indent: Int
        public var text: String
    }

    private static let listMarker = try! NSRegularExpression(
        pattern: #"^( *)([-+*]|[0-9]{1,9}[.)])[ \t]+(.*)$"#
    )

    public static func listRows(_ content: String) -> [ProseRow] {
        var rows: [ProseRow] = []
        for line in content.components(separatedBy: "\n") {
            let expanded = line.replacingOccurrences(of: "\t", with: "    ")
            let ns = expanded as NSString
            let compact = expanded.filter { !$0.isWhitespace }
            let isRule = compact.count >= 3 && Set(compact).count == 1
                && compact.first.map { "-*".contains($0) } == true
            if !isRule, let match = listMarker.firstMatch(
                in: expanded, range: NSRange(location: 0, length: ns.length)
            ) {
                let token = ns.substring(with: match.range(at: 2))
                rows.append(ProseRow(marker: "-+*".contains(token) ? "•" : token,
                    indent: match.range(at: 1).length, text: ns.substring(with: match.range(at: 3))))
            } else if let last = rows.last, last.marker != nil,
                      !expanded.trimmingCharacters(in: .whitespaces).isEmpty,
                      !isRule,
                      !expanded.trimmingCharacters(in: .whitespaces).hasPrefix("#"),
                      !expanded.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                rows[rows.count - 1].text += "\n" + expanded.trimmingCharacters(in: .whitespaces)
            } else if rows.last?.marker == nil, !rows.isEmpty {
                rows[rows.count - 1].text += "\n" + line
            } else {
                rows.append(ProseRow(marker: nil, indent: 0, text: line))
            }
        }
        return rows
    }

    private static let providerCitation = try! NSRegularExpression(
        pattern: "\u{E200}cite[^\u{E201}]*[\u{E201}]|\u{E200}(?:c(?:i(?:t(?:e[^\u{E201}]*)?)?)?)?$"
    )

    public static func visibleText(_ content: String) -> String {
        guard content.contains("\u{E200}") else { return content }
        return providerCitation.stringByReplacingMatches(
            in: content, range: NSRange(content.startIndex..., in: content), withTemplate: "")
    }

    public static func blocks(_ content: String) -> [ChatContentBlock] {
        let content = visibleText(content)
        guard content.contains("```") else { return [.prose(content)] }

        var blocks: [ChatContentBlock] = []
        var prose: [Substring] = []
        var code: [Substring] = []
        var fence: (ticks: Int, language: String?)?

        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)

        func flushProse() {
            guard !prose.isEmpty else { return }
            let text = prose.joined(separator: "\n")
            prose.removeAll()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            blocks.append(.prose(text))
        }

        func flushCode(language: String?) {
            blocks.append(.code(language: language, code: code.joined(separator: "\n")))
            code.removeAll()
        }

        for line in lines {
            let leading = line.drop { $0 == " " || $0 == "\t" }
            let ticks = leading.prefix { $0 == "`" }.count

            if let open = fence {
                let isClose = ticks >= open.ticks
                    && leading.dropFirst(ticks).trimmingCharacters(in: .whitespaces).isEmpty
                if isClose {
                    flushCode(language: open.language)
                    fence = nil
                } else {
                    code.append(line)
                }
                continue
            }

            if ticks >= 3 {
                let info = leading.dropFirst(ticks).trimmingCharacters(in: .whitespaces)
                if !info.contains("`") {
                    flushProse()
                    fence = (ticks: ticks, language: info.isEmpty ? nil : info)
                    continue
                }
            }

            prose.append(line)
        }

        if let open = fence {
            flushCode(language: open.language)
        } else {
            flushProse()
        }

        return blocks.isEmpty ? [.prose(content)] : blocks
    }
}
