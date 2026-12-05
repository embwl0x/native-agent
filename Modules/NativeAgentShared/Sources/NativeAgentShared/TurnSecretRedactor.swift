import Foundation
import Synchronization

// Blueprint: | `TurnSecretRedactor.swift` | `TurnSecretRedactor`: shared credential recognition; callers own size bounds |

public enum TurnSecretRedactor {
    // Pagination cursors are inputs, not credentials.
    private static let credentialName = #"(?!(?:next|pagination)_token(?![\w-]))"#
        + #"(?:[\w-]*(?:password|passwd|passphrase|token|secret(?:[_-]?key|hex)?|cookies?)"#
        + #"|(?:[\w-]*[_-])?(?:(?:api|access|private)[_-]?key)|authorization)"#

    private static let namedValueGuard = #"(?!(?:https?|ftp)://)(?!(?:Bearer|Basic)\s)"#
    private static let quotedValue = #""(?:\\.|[^"\\])*(?:"|$)|'(?:\\.|[^'\\])*(?:'|$)"#
    /// Eight or more characters with a digit or a lower-to-upper turn: an issued value, not a word. Patterns compile case-insensitive, so the turn is
    /// matched case-sensitively here.
    private static let provenValue = #"(?=[^\s"']{8,})(?=[^\s"']*(?:[0-9]|(?-i:[a-z][A-Z])))[^\s"']+"#

    public static func isCredentialName(_ name: String) -> Bool {
        name.range(of: "^" + credentialName + "$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let secretPatterns: [(String, NSRegularExpression)] = {
        let specs: [(String, String, NSRegularExpression.Options)] = [
            ("NAMED_SECRET", #"\\+""# + credentialName + #"\\+"\s*:\s*\\+".*?(?:\\+"(?=\s*[,}\]]|$)|$)"#, [.caseInsensitive, .dotMatchesLineSeparators]),
            ("NAMED_SECRET", #"["']"# + credentialName + #"["']\s*[:=]\s*(?:"(?:\\.|[^"\\])*(?:"|$)|'(?:\\.|[^'\\])*(?:'|$)|[^\s,}\]]+)"#, [.caseInsensitive]),
            // A bot token is a whole-number bot id (bare, or after `bot` in a Bot API URL), a colon, and a secret of 30 or more URL-safe characters (34 or
            // 35 as issued). Record ids join words, epoch seconds and UUIDs with colons, so the shape stops there: digits after a digit and a `.` are a
            // decimal's fraction, never a bot id (a token after a sentence's full stop still is one); a run shorter than 30 is no secret; a UUID (36,
            // dashed hex) is the record's own identifier, never a token's secret.
            ("TELEGRAM_TOKEN", #"(?:bot\d+|(?<!\d\.)\b\d{6,})(?::|%3[Aa])"#
                + #"(?![0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?![A-Za-z0-9_-]))[A-Za-z0-9_-]{30,}"#, [.caseInsensitive]),
            // An assignment to a credential name is a secret at any length (`password=hunter2`); a colon value or a provider label's value
            // must prove itself, so prose keeps its words ("Key: yes", "token: 42"). Quoted values are cut at any length. URLs are prose, and an
            // auth scheme word is not the value: the Bearer and Basic shapes take the whole header.
            ("NAMED_SECRET", #"(?<![\w-])"# + credentialName + #"(?![A-Za-z0-9])(?:\s*=\s*"# + namedValueGuard + #"(?:"# + quotedValue
                + #"|[^\s"']+)|\s*:\s*"# + namedValueGuard + #"(?:"# + quotedValue + "|" + provenValue + "))", [.caseInsensitive]),
            ("NAMED_SECRET", #"(?<![\w-])(?:[A-Za-z0-9]+[_-]){0,3}(?:key|openai|anthropic|github)(?![A-Za-z0-9])\s*[=:]\s*"#
                + namedValueGuard + #"(?:"# + quotedValue + "|" + provenValue + ")", [.caseInsensitive]),
            ("BEARER_TOKEN", #"\bBearer\s+[A-Za-z0-9._~+/=-]+"#, [.caseInsensitive]),
        ]
        let patterns = specs.map { kind, pattern, options in
            guard let expression = try? NSRegularExpression(pattern: pattern, options: options.union(.caseInsensitive)) else {
                preconditionFailure("Turn presentation redaction pattern failed: \(kind)")
            }
            return (kind, expression)
        }
        return Array(patterns.prefix(2)) + credentialPatterns.filter { $0.0 != "BEARER_TOKEN" } + Array(patterns.suffix(4))
    }()

    public static let credentialPatterns: [(String, NSRegularExpression)] = {
        let specs: [(String, String, NSRegularExpression.Options)] = [
            (
                "PRIVATE_KEY",
                "-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----",
                [.dotMatchesLineSeparators]
            ),
            ("GITHUB_TOKEN", "\\b(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{30,})\\b", []),
            ("PGP_BLOCK", #"-----BEGIN PGP (?:MESSAGE|PRIVATE KEY BLOCK)-----.*?-----END PGP (?:MESSAGE|PRIVATE KEY BLOCK)-----"#,
                [.dotMatchesLineSeparators]),
            ("AWS_ACCESS_KEY", #"\bAKIA[A-Z0-9]{16}\b"#, []),
            ("AWS_BEDROCK_API_KEY", #"\b(?:ABSK[A-Za-z0-9+/]{20,}={0,2}|bedrock-api-key-[A-Za-z0-9+/=%]{20,})"#, []),
            // Base64 proves itself by a digit, +, /, = or a lower-to-upper turn; "Basic training" is prose.
            ("BASIC_AUTH", #"\bBasic\s+(?=[A-Za-z0-9+/]*(?:[0-9+/=]|(?-i:[a-z][A-Z])))[A-Za-z0-9+/]{8,}={0,2}"#, []),
            ("AUTHENTICATED_URL", #"\b[A-Za-z][A-Za-z0-9+.-]*://[^\s/@:]+:[^\s/@]+@[^\s/]+"#, []),
            ("COOKIE", #"\b(?:Set-Cookie|Cookie)\s*:\s*[^\r\n]+"#, []),
            ("HUGGINGFACE_TOKEN", #"\bhf_[A-Za-z0-9]{20,}\b"#, []),
            ("GITLAB_TOKEN", #"\bglpat-[A-Za-z0-9_-]{20,}\b"#, []),
            ("GOOGLE_OAUTH_TOKEN", #"\bya29\.[A-Za-z0-9_-]+"#, []),
            ("STRIPE_WEBHOOK_SECRET", #"\bwhsec_[A-Za-z0-9]{16,}\b"#, []),
            ("XAI_KEY", #"\bxai-[A-Za-z0-9_-]{20,}\b"#, []),
            ("GROQ_KEY", #"\bgsk_[A-Za-z0-9_-]{20,}\b"#, []),
            ("NPM_TOKEN", #"\bnpm_[A-Za-z0-9]{20,}\b"#, []),
            ("SENDGRID_KEY", #"\bSG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}"#, []),
            ("JWT", "\\beyJ[A-Za-z0-9_-]{8,}\\.eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}", []),
            ("OPENAI_KEY", "\\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}\\b", []),
            ("ANTHROPIC_KEY", "\\bsk-ant-[A-Za-z0-9_-]{20,}\\b", []),
            ("META_KEY", "\\bLLM_[0-9]+_[A-Za-z0-9._~+/=-]+", []),
            ("STRIPE_KEY", "\\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}\\b", []),
            ("SLACK_TOKEN", "\\bxox[baprs]-[A-Za-z0-9-]{20,}|\\bxapp-[A-Za-z0-9-]{20,}\\b", []),
            ("GOOGLE_API_KEY", "\\bAIza[0-9A-Za-z_-]{25,}\\b", []),
            ("BEARER_TOKEN", "\\bBearer\\s+[A-Za-z0-9._~+/=-]{20,}\\b", [.caseInsensitive]),
        ]
        return specs.map { kind, pattern, options in
            guard let expression = try? NSRegularExpression(pattern: pattern, options: options.union(.caseInsensitive)) else {
                preconditionFailure("Credential redaction pattern failed: \(kind)")
            }
            return (kind, expression)
        }
    }()

    /// ASCII credential introducers avoid unnecessary regex work; Unicode always reaches ICU recognition.
    public static func mayContainCredential(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        for i in bytes.indices {
            let byte = bytes[i]
            if byte >= 128 || byte == 45 || byte == 95 || byte == 46 || byte == 58 { return true }
            let lower = byte | 32
            if lower == 98, i + 5 < bytes.count,
               (bytes[i + 1] | 32) == 101, (bytes[i + 2] | 32) == 97, (bytes[i + 3] | 32) == 114,
               (bytes[i + 4] | 32) == 101, (bytes[i + 5] | 32) == 114 { return true }
            if lower == 97, i + 3 < bytes.count,
               (bytes[i + 1] | 32) == 105, (bytes[i + 2] | 32) == 122, (bytes[i + 3] | 32) == 97 { return true }
            if lower == 97, i + 3 < bytes.count,
               (bytes[i + 1] | 32) == 107, (bytes[i + 2] | 32) == 105, (bytes[i + 3] | 32) == 97 { return true }
            if lower == 98, i + 4 < bytes.count,
               (bytes[i + 1] | 32) == 97, (bytes[i + 2] | 32) == 115,
               (bytes[i + 3] | 32) == 105, (bytes[i + 4] | 32) == 99 { return true }
        }
        return false
    }

    /// `<credential name> = <value>` with the name captured separately, so the label survives and only a value that PROVES itself a secret is cut.
    private static let displayNamedSecretPattern: NSRegularExpression = {
        let pattern = #"((?<![\w-])"# + credentialName + #"(?![A-Za-z0-9])["']?\s*[=:]\s*["']?)([^\s"']+)"#
        guard let expression = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive]
        ) else {
            preconditionFailure("Display named-secret pattern failed")
        }
        return expression
    }()

    /// Token-shaped: a long unbroken run that mixes character classes the way an issued credential does and an English word does not.
    private static func isTokenShaped(_ value: String) -> Bool {
        guard value.count >= 16 else { return false }
        let hasDigit = value.contains(where: \.isNumber)
        let hasLetter = value.contains(where: \.isLetter)
        let hasUpper = value.contains(where: { $0.isUppercase })
        let hasLower = value.contains(where: { $0.isLowercase })
        return (hasDigit && hasLetter) || (hasUpper && hasLower && value.count >= 24)
    }

    public static func redactDisplayText(_ value: String) -> String {
        var text = redactText(value, patterns: credentialPatterns) { kind, _ in "[REDACTED_\(kind)]" }
        let nsText = text as NSString
        let named = displayNamedSecretPattern.matches(
            in: text, options: [], range: NSRange(location: 0, length: nsText.length)
        )
        for match in named.reversed() where match.numberOfRanges == 3 {
            let valueRange = match.range(at: 2)
            guard valueRange.location != NSNotFound else { continue }
            let candidate = (text as NSString).substring(with: valueRange)
            guard isTokenShaped(candidate) else { continue }
            text = (text as NSString).replacingCharacters(
                in: valueRange, with: "[REDACTED_NAMED_SECRET]"
            )
        }
        return text
    }

    private static let memo = TextMemo<String>(byteBound: 48 << 20)

    public static func redactText(_ value: String) -> String {
        memo.value(for: value) { text in
            redactText(text, patterns: secretPatterns) { kind, _ in "[REDACTED_\(kind)]" }
        }
    }

    public static func redactText(_ value: String, replacement: (String, String) -> String) -> String {
        redactText(value, patterns: secretPatterns, replacement: replacement)
    }

    public static func redactText(_ value: String, patterns: [(String, NSRegularExpression)],
                                  replacement: (String, String) -> String) -> String {
        var text = value
        for (kind, expression) in patterns {
            let nsText = text as NSString
            let matches = expression.matches(
                in: text,
                options: [],
                range: NSRange(location: 0, length: nsText.length)
            )
            // Each policy still sees the entire preceding policy's result. Assemble its edits once instead of copying the full document once per credential
            // match.
            if !matches.isEmpty {
                var safe = "", start = 0
                safe.reserveCapacity(text.utf8.count)
                for match in matches {
                    var range = match.range
                    // Bare pairs keep their labels. Cursors remain usable; assignments and explicit credential names need no shape proof.
                    if kind == "NAMED_SECRET", !#""'\"#.utf16.contains(nsText.character(at: range.location)) {
                        let whole = nsText.substring(with: range)
                        guard let colon = whole.firstIndex(where: { $0 == "=" || $0 == ":" }) else { continue }
                        let value = whole[whole.index(after: colon)...].drop(while: \.isWhitespace)
                        let name = String(whole[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !["next_token", "pagination_token"].contains(name.lowercased()),
                              whole[colon] == "=" || isCredentialName(name) || isTokenShaped(String(value))
                        else { continue }
                        let offset = (String(whole[..<value.startIndex]) as NSString).length
                        range = NSRange(location: range.location + offset, length: range.length - offset)
                    }
                    safe += nsText.substring(with: NSRange(location: start, length: range.location - start))
                    safe += replacement(kind, nsText.substring(with: range))
                    start = range.location + range.length
                }
                safe += nsText.substring(from: start)
                text = safe
            }
        }
        return text
    }
}

/// A pure function's results by their text, keyed on the text's exact UTF-8 bytes (canonically equivalent spellings can differ). Bounded by
/// bytes; past the bound it starts over.
public final class TextMemo<Value: Sendable>: Sendable {
    private struct State: Sendable {
        var values: [Data: Value] = [:]
        var bytes = 0
    }

    private let state = Mutex(State())
    private let byteBound: Int
    private let size: @Sendable (Value) -> Int

    public init(byteBound: Int, size: @escaping @Sendable (Value) -> Int) {
        self.byteBound = byteBound
        self.size = size
    }

    public func value(for text: String, compute: (String) -> Value) -> Value {
        let key = Data(text.utf8)
        if let known = state.withLock({ $0.values[key] }) { return known }

        let result = compute(text)
        let cost = key.count + size(result)
        guard cost <= byteBound / 8 else { return result }

        state.withLock { state in
            if state.bytes + cost > byteBound {
                state.values.removeAll(keepingCapacity: true)
                state.bytes = 0
            }
            if state.values.updateValue(result, forKey: key) == nil { state.bytes += cost }
        }
        return result
    }
}

extension TextMemo where Value == String {
    public convenience init(byteBound: Int) { self.init(byteBound: byteBound) { $0.utf8.count } }
}
