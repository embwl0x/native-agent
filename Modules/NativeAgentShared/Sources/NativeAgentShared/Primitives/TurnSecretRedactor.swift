import Foundation
import Synchronization

// Blueprint: | `TurnSecretRedactor.swift` | `TurnSecretRedactor`: shared credential recognition; callers own size bounds. `TextMemo` holds what a text came to, in two halves: a full half becomes the past one and what is asked for again moves out of it, so a long reading never drops what every turn asks |

public enum TurnSecretRedactor {
    private static let credentialName = #"(?!(?:next|pagination)_token(?![\w-]))"#
        + #"(?:[\w-]*(?:password|passwd|passphrase|token|secret(?:[_-]?key|hex)?|cookies?)"#
        + #"|(?:[\w-]*[_-])?(?:(?:api|access|private)[_-]?key)|authorization)"#

    private static let valueEnds = #"["']?(?=[\s,;)}\]]|$)"#
    private static let bracketed = #"[\[{(](?![A-Z0-9-]+\}[A-Za-z0-9+/=]{8}|[\[{(\s]*["'](?=[^\s"']*[0-9])[^\s"']{8,}["'])"#
    private static let notAValue = "(?!" + bracketed + #")(?!["']?(?:\$\([^)]*\)|\$\{[^}]*\}|nil|null|none|undefined|true|false)"# + valueEnds
        + #")(?!(?:""|'')(?=[\s,;)}\]]|$))"#
    private static let namedValueGuard = #"(?!(?:https?|ftp)://)(?!(?:Bearer|Basic)\s)"# + notAValue
    private static let quotedValue = #"(?:[\[{(]+\s*)?(?:"(?:\\.|[^"\\])*(?:"|$)|'(?:\\.|[^'\\])*(?:'|$))"#
    private static let slackTokenPrefix = #"\b(?:xox[baprs]|xapp|xoxe(?:\.xoxp)?)-"#
    private static let provenValue = #"(?=[^\s"']{8,})(?=[^\s"']*(?:[0-9]|(?-i:[a-z][A-Z])))[^\s"']+"#
    private static let keyShaped = #"["']?(?=[^\s"'{}\[\]()<>,;]*[0-9])(?=[^\s"'{}\[\]()<>,;]*[A-Za-z])[^\s"'{}\[\]()<>,;]{16,}["']?"#

    private static let credentialWords = [
        "password", "passwd", "passphrase", "token", "secret", "cookie", "authorization",
        "api_key", "api-key", "apikey", "access_key", "access-key", "accesskey", "private_key", "private-key", "privatekey",
    ]

    private static let credentialNames = SecretPatterns([
        .init("CREDENTIAL_NAME", "^" + credentialName + "$", signs: [credentialWords]),
    ])

    public static func isCredentialName(_ name: String) -> Bool { credentialNames.matches(name) }

    private static let quotedNames: [SecretPatterns.Pattern] = [
        .init("NAMED_SECRET", #"\\+""# + credentialName + #"\\+"\s*:\s*\\+".*?(?:\\+"(?=\s*[,}\]]|$)|$)"#,
              signs: [[#"\""#], credentialWords, [":"]], options: [.caseInsensitive, .dotMatchesLineSeparators]),
        .init("NAMED_SECRET", #"["']"# + credentialName + #"["']\s*[:=]\s*"# + notAValue + "(?:" + quotedValue + #"|[^\s,}\]]+)"#,
              signs: [["\"", "'"], credentialWords, [":", "="]]),
    ]

    private static let looseSecrets: [SecretPatterns.Pattern] = [
        .init("TELEGRAM_TOKEN", #"(?:bot\d+|(?<!\d\.)\b\d{6,})(?::|%3[Aa])"#
            + #"(?![0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?![A-Za-z0-9_-]))[A-Za-z0-9_-]{30,}"#, signs: [[":", "%3a"]]),
        .init("NAMED_SECRET", #"(?<![\w-])"# + credentialName + #"(?![A-Za-z0-9])(?:\s*=\s*"# + namedValueGuard + #"(?:"# + quotedValue
            + #"|[^\s"']+)|\s*:\s*"# + namedValueGuard + #"(?:"# + quotedValue + "|" + provenValue + "))", signs: [credentialWords, [":", "="]]),
        .init("NAMED_SECRET", #"(?<![\w-])(?:[A-Za-z0-9]+[_-]){0,3}(?:key|openai|anthropic|github)(?![A-Za-z0-9])\s*[=:]\s*"#
            + namedValueGuard + keyShaped, signs: [["key", "openai", "anthropic", "github"], [":", "="]]),
        .init("BEARER_TOKEN", #"\bBearer\s+[A-Za-z0-9._~+/=-]+"#, signs: [["bearer"]]),
    ]

    private static let slackToken = SecretPatterns.Pattern("SLACK_TOKEN", slackTokenPrefix + #"[A-Za-z0-9-]{20,}"#, signs: [["xox", "xapp-"]])

    private static let credentials: [SecretPatterns.Pattern] = [
        .init("PRIVATE_KEY", #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\z)"#,
              signs: [["-----begin "], ["private key-----"]], options: [.caseInsensitive, .dotMatchesLineSeparators]),
        .init("GITHUB_TOKEN", #"\b(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{30,})\b"#,
              signs: [["ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_"]]),
        .init("PGP_BLOCK", #"-----BEGIN PGP (?:MESSAGE|PRIVATE KEY BLOCK)-----.*?(?:-----END PGP (?:MESSAGE|PRIVATE KEY BLOCK)-----|\z)"#,
              signs: [["-----begin pgp "]], options: [.caseInsensitive, .dotMatchesLineSeparators]),
        .init("AWS_ACCESS_KEY", #"\bAKIA[A-Z0-9]{16}\b"#, signs: [["akia"]]),
        .init("AWS_BEDROCK_API_KEY", #"\b(?:ABSK[A-Za-z0-9+/]{20,}={0,2}|bedrock-api-key-[A-Za-z0-9+/=%]{20,})"#,
              signs: [["absk", "bedrock-api-key-"]]),
        .init("BASIC_AUTH", #"\bBasic\s+(?=[A-Za-z0-9+/]*(?:[0-9+/=]|(?-i:[a-z][A-Z])))[A-Za-z0-9+/]{8,}={0,2}"#, signs: [["basic"]]),
        .init("AUTHENTICATED_URL", #"\b[A-Za-z][A-Za-z0-9+.-]*://[^\s/@:]+:[^\s/@]+@[^\s/]+"#, signs: [["://"], ["@"]]),
        .init("COOKIE", #"\b(?:Set-Cookie|Cookie)\s*:\s*[^\r\n]+"#, signs: [["cookie"], [":"]]),
        .init("HUGGINGFACE_TOKEN", #"\bhf_[A-Za-z0-9]{20,}\b"#, signs: [["hf_"]]),
        .init("GITLAB_TOKEN", #"\bglpat-[A-Za-z0-9_-]{20,}\b"#, signs: [["glpat-"]]),
        .init("GOOGLE_OAUTH_TOKEN", #"\bya29\.[A-Za-z0-9_-]+"#, signs: [["ya29."]]),
        .init("STRIPE_WEBHOOK_SECRET", #"\bwhsec_[A-Za-z0-9]{16,}\b"#, signs: [["whsec_"]]),
        .init("XAI_KEY", #"\bxai-[A-Za-z0-9_-]{20,}\b"#, signs: [["xai-"]]),
        .init("GROQ_KEY", #"\bgsk_[A-Za-z0-9_-]{20,}\b"#, signs: [["gsk_"]]),
        .init("NPM_TOKEN", #"\bnpm_[A-Za-z0-9]{20,}\b"#, signs: [["npm_"]]),
        .init("SENDGRID_KEY", #"\bSG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}"#, signs: [["sg."]]),
        .init("JWT", #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#, signs: [[".eyj"]]),
        .init("OPENAI_KEY", #"\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}\b"#, signs: [["sk-"]]),
        .init("ANTHROPIC_KEY", #"\bsk-ant-[A-Za-z0-9_-]{20,}\b"#, signs: [["sk-ant-"]]),
        .init("META_KEY", #"\bLLM_[0-9]+_[A-Za-z0-9._~+/=-]+"#, signs: [["llm_"]]),
        .init("STRIPE_KEY", #"\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}\b"#, signs: [["sk_live_", "sk_test_", "rk_live_", "rk_test_"]]),
        slackToken,
        .init("GOOGLE_API_KEY", #"\bAIza[0-9A-Za-z_-]{25,}\b"#, signs: [["aiza"]]),
        .init("BEARER_TOKEN", #"\bBearer\s+[A-Za-z0-9._~+/=-]{20,}\b"#, signs: [["bearer"]]),
    ]

    public static let credentialPatterns = SecretPatterns(credentials)
    private static let secretPatterns = SecretPatterns(quotedNames + credentials.filter { $0.kind != "BEARER_TOKEN" } + looseSecrets)

    private static let pendingSlackToken = try! NSRegularExpression(
        pattern: slackTokenPrefix + #"[A-Za-z0-9-]{0,19}\z"#, options: .caseInsensitive
    )

    public static func redactSlackPreview(_ value: String) -> String {
        let range = NSRange(value.startIndex..., in: value)
        let completeText = pendingSlackToken.firstMatch(in: value, range: range).map {
            (value as NSString).substring(to: $0.range.location)
        } ?? value
        return redactText(completeText)
    }

    public static func redactSlackTokens(in parts: [String]) -> [String] {
        let text = parts.joined()
        let fullRange = NSRange(text.startIndex..., in: text)
        let matches = slackToken.expression.matches(in: text, range: fullRange)
        guard !matches.isEmpty else { return parts }
        let marker = "[REDACTED_SLACK_TOKEN]"
        var offset = 0
        var nextMatch = 0
        return parts.map { part in
            guard !part.isEmpty else { return part }
            let source = part as NSString
            let partRange = NSRange(location: offset, length: source.length)
            offset = NSMaxRange(partRange)
            var safe = "", copied = 0
            while nextMatch < matches.count, matches[nextMatch].range.location < offset {
                let range = matches[nextMatch].range
                let overlap = NSIntersectionRange(partRange, range)
                let start = overlap.location - partRange.location
                safe += source.substring(with: NSRange(location: copied, length: start - copied))
                safe += overlap.length >= marker.utf16.count ? marker : "*"
                copied = start + overlap.length
                if NSMaxRange(range) > offset { break }
                nextMatch += 1
            }
            return copied == 0 ? part : safe + source.substring(from: copied)
        }
    }

    public static func containsCredential(_ value: String) -> Bool { credentialPatterns.matches(value) }

    private static let displayNamedSecret = SecretPatterns([
        .init("NAMED_SECRET", #"((?<![\w-])"# + credentialName + #"(?![A-Za-z0-9])["']?\s*[=:]\s*["']?)([^\s"']+)"#,
              signs: [credentialWords, [":", "="]]),
    ])

    private static func isTokenShaped(_ value: String) -> Bool {
        guard value.count >= 16 else { return false }
        let hasDigit = value.contains(where: \.isNumber)
        let hasLetter = value.contains(where: \.isLetter)
        let hasUpper = value.contains(where: { $0.isUppercase })
        let hasLower = value.contains(where: { $0.isLowercase })
        return (hasDigit && hasLetter) || (hasUpper && hasLower && value.count >= 24)
    }

    public static func redactDisplayText(_ value: String) -> String {
        displayNamedSecret.rewriting(redactText(value, patterns: credentialPatterns) { kind, _ in "[REDACTED_\(kind)]" }) { pattern, text in
            var safe = text as NSString
            for match in pattern.expression.matches(in: text, range: NSRange(location: 0, length: safe.length)).reversed() {
                let value = match.range(at: 2)
                guard isTokenShaped(safe.substring(with: value)) else { continue }
                safe = safe.replacingCharacters(in: value, with: "[REDACTED_NAMED_SECRET]") as NSString
            }
            return safe as String
        }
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

    public static func redactText(_ value: String, patterns: SecretPatterns, replacement: (String, String) -> String) -> String {
        patterns.rewriting(value) { pattern, text in
            let nsText = text as NSString
            let matches = pattern.expression.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            guard !matches.isEmpty else { return nil }
            var safe = "", start = 0
            safe.reserveCapacity(text.utf8.count)
            for match in matches {
                var range = match.range
                if pattern.kind == "NAMED_SECRET", !#""'\"#.utf16.contains(nsText.character(at: range.location)) {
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
                safe += replacement(pattern.kind, nsText.substring(with: range))
                start = range.location + range.length
            }
            return safe + nsText.substring(from: start)
        }
    }
}

public final class TextMemo<Value: Sendable>: Sendable {
    private struct State: Sendable {
        var values: [Data: Value] = [:]
        var past: [Data: Value] = [:]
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
        let (known, stands) = state.withLock { state -> (Value?, Bool) in
            if let known = state.values[key] { return (known, true) }
            return (state.past[key], false)
        }
        if let known, stands { return known }

        let result = known ?? compute(text)
        let cost = key.count + size(result)
        guard cost <= byteBound / 8 else { return result }

        state.withLock { state in
            if state.bytes + cost > byteBound / 2 {
                state.past = state.values
                state.values = [:]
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
