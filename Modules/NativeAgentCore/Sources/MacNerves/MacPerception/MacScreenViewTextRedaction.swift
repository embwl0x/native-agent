import ApplicationServices
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `MacScreenViewTextRedaction.swift` | Shared AX field, legend and label redaction decisions |

public enum MacScreenViewTextRedaction {
    public static let secretFieldLabelTokens: [String] = [
        "password", "passcode", "passphrase", "secret", "api key", "api-key",
        "token", "pin code", "security code", "2fa", "one-time code",
    ]
    public static let secretLabelTokens = secretFieldLabelTokens.filter {
        $0 != "pin code" && $0 != "one-time code"
    } + [
        "two-factor", "two factor", "one-time", "one time", "otp", "totp", "apikey",
        "recovery", "verification code",
        "auth code", "authentication code", "access key", "private key",
        "pin", "code", "pincode", "authcode",
        "cvv", "cvc", "csc", "card verification", "card security",
        "seed phrase", "recovery phrase", "seed words", "recovery words",
        "mnemonic", "backup phrase", "secret phrase", "card number",
    ]
    public static let cardVerificationLabelTokens: [String] = [
        "cvv", "cvc", "csc", "cvv2", "cid",
        "security code", "card verification", "card security",
    ]
    public static let seedPhraseLabelTokens: [String] = [
        "seed phrase", "recovery phrase", "seed words", "recovery words",
        "mnemonic", "backup phrase", "secret phrase", "secret recovery phrase",
    ]
    public static let proseFunctionWords: Set<String> = [
        "the", "and", "that", "this", "with", "for", "are", "was", "not",
        "but", "have", "from", "they", "his", "her", "has", "had", "were",
        "been", "will", "can", "out", "how", "why", "when", "what", "who",
        "which", "there", "here", "then", "than", "into", "just", "like",
        "some", "more", "most", "only", "very", "after", "before", "because",
        "them", "him", "your", "our", "their", "its", "would", "could",
        "should", "said", "says", "our", "you",
    ]
    public static let codeDisqualifiers: [String] = [
        "zip", "postal", "post code", "area", "country", "dial", "promo",
        "coupon", "discount", "error", "status", "color", "colour", "qr",
        "barcode", "bar code", "source", "product", "language", "currency",
        "airport", "region", "state", "sort code", "swift code", "referral",
        "invite", "tracking",
    ]
    public static let knownSecretPrefixes: [String] = [
        "sk-", "sk_", "pk_", "rk_", "ghp_", "gho_", "ghu_", "ghs_",
        "github_pat_", "xoxb-", "xoxp-", "xoxa-", "akia", "asia", "aiza",
        "ya29.", "eyj", "npm_", "glpat-", "shpat_",
    ]
    public static let maxLabelChars = 40
    public static let maxValueChars = 128
    public static let proximityPoints: Double = 240
    public static func redactedText(_ secret: String, reason: String) -> JSONValue {
        guard case .object(var object) =
            MacInjectionResultRedaction.redactedSecret(secret) else {
            return .object(["redacted": .bool(true), "reason": .string(reason)])
        }
        object["reason"] = .string(reason)
        return .object(object)
    }
    public static func standaloneSecretReason(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if isMaskedRun(text) { return "masked_secret" }
        if isOneTimeCode(text) { return "otp_shape" }
        if let inline = inlineLabeledSecretReason(text) { return inline }
        if isPaymentCardNumber(text) { return "card_number_shape" }
        if isRecoveryPhrase(text) { return "recovery_phrase_shape" }
        if isHighEntropyToken(text) { return "high_entropy_token" }
        if isBase64Token(text) { return "high_entropy_token" }
        return nil
    }
    public static func isCardVerificationLabel(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty, text.count <= maxLabelChars else { return false }
        return cardVerificationLabelTokens.contains { token in
            guard token.count <= 3 else { return text.contains(token) }
            return text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .contains { $0.lowercased() == token }
        }
    }
    public static func isSeedPhraseLabel(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty, text.count <= maxLabelChars else { return false }
        return seedPhraseLabelTokens.contains { text.contains($0) }
    }
    static func isShortCodeValue(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3, text.count <= 4 else { return false }
        return text.allSatisfy { $0.isNumber }
    }
    public static func looksLikeSecretLabel(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty, text.count <= maxLabelChars else { return false }
        let present = secretLabelTokens.filter { text.contains($0) }
        guard !present.isEmpty else { return false }
        let words = captionWords(text)
        let named = present.filter { $0.count > 4 || captionContainsWord(words, anyOf: [$0, $0 + "s"]) }
        guard named.allSatisfy({ $0 == "code" || $0 == "pin" }) else { return true }
        return !named.isEmpty && !codeDisqualifiers.contains { text.contains($0) }
    }
    static func applied(
        to item: MacScreenViewBuilder.VisibleText,
        from node: MacAXNode,
        context: NodeSecretContext
    ) -> MacScreenViewBuilder.VisibleText {
        let verdict: JSONValue? = node.attributes.title != nil
            ? redactedLegendString(item.text, valueChars: .max, caption: context.caption(for: item.text, of: node))
            : redactedNodeValue(node.attributes, valueChars: .max, caption: context.caption(at: node.path))
        guard case .object(let object)? = verdict else { return item }
        let reason = object["reason"]?.stringValue ?? "protected_value"
        return MacScreenViewBuilder.VisibleText(text: item.text, frame: item.frame, redactionReason: reason)
    }
    public static func redactedLegendString(
        _ text: String,
        valueChars: Int,
        under label: String? = nil,
        caption: CaptionKinds = .none
    ) -> JSONValue {
        if let reason = standaloneSecretReason(text) ?? caption.merged(with: CaptionKinds(caption: label)).reason(for: text) {
            return redactedText(text, reason: reason)
        }
        return .string(MacAccessibilityReader.truncate(text, to: valueChars))
    }
    public static func redactedElementJSON(
        _ value: JSONValue,
        valueChars: Int = MacAXLimits.hardValueChars,
        under ownLabel: String? = nil,
        caption: CaptionKinds = .none
    ) -> JSONValue {
        guard case .object(var object) = value else { return value }
        let nameKeys = ["label", "title"]
        var label = ownLabel
        for key in nameKeys {
            guard case .string(let raw)? = object[key] else { continue }
            label = label ?? raw
            object[key] = redactedLegendString(raw, valueChars: valueChars)
        }
        if case .string(let raw)? = object["value"] {
            object["value"] = redactedLegendString(raw, valueChars: valueChars, under: label, caption: caption)
        }
        return .object(object)
    }
    static func strictSecretField(_ attributes: MacAXAttributes, fieldHints: [String?]) -> Bool {
        MacScreenViewBuilder.isSecretField(role: attributes.role, subrole: attributes.subrole,
            label: attributes.title, value: attributes.value)
            || fieldHints.compactMap { $0 }.contains { hint in
                guard hint.utf8.prefix(16_385).count <= 16_384 else { return true }
                let words = captionWords(hint)
                return MacScreenViewBuilder.isSecretField(role: attributes.role, subrole: attributes.subrole, label: hint)
                    || captionContainsWord(words, anyOf: ["password", "passcode", "pin", "passkey"])
                    || ["password", "passcode", "passkey"].contains { hint.localizedCaseInsensitiveContains($0) }
                    || hint.range(of: #"(?i)^pin(field|entry|input|code|text)"#, options: .regularExpression) != nil
            }
    }

    static func protectedPath(_ raw: String, dataRoot: URL) throws -> Bool {
        guard raw.utf8.prefix(16_385).count <= 16_384 else { return true }
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let path: String
        if raw.lowercased().hasPrefix("file:") {
            guard let url = URL(string: raw), url.isFileURL, url.path.hasPrefix("/") else { return true }
            path = url.path
        } else {
            guard raw.hasPrefix("/") || raw.hasPrefix("~/") else { return false }
            path = (raw as NSString).expandingTildeInPath
        }
        if MacControlSensitivePathFence.reason(forPath: path) != nil { return true }
        let candidate = URL(fileURLWithPath: path).standardizedFileURL
        let credentials = dataRoot.appendingPathComponent("credentials", isDirectory: true).standardizedFileURL
        if NativeAgentWorkspaceRoot.relativePath(candidate.path.lowercased(), under: credentials.path.lowercased()) != nil { return true }
        let resolved = candidate.resolvingSymlinksInPath()
        let resolvedCredentials = credentials.resolvingSymlinksInPath()
        if NativeAgentWorkspaceRoot.relativePath(resolved.path.lowercased(), under: resolvedCredentials.path.lowercased()) != nil { return true }
        if try MacControlSensitivePathFence.isCredentialPath(resolved, dataRoot: dataRoot) { return true }
        return try SenseSandboxProfile.containsResolved(resolved, roots: [resolvedCredentials])
    }

    public static func redactedNodeFields(
        _ node: MacAXNode,
        valueChars: Int = MacAXLimits.hardValueChars,
        context: NodeSecretContext,
        strictMasks: [MacAXFrame]? = nil,
        dataRoot: URL? = nil,
        scrub: (String) -> String = { $0 }
    ) -> [String: JSONValue] {
        let attributes = node.attributes
        var object: [String: JSONValue] = [
            "role": .string(attributes.role),
            "enabled": attributes.enabled.map(JSONValue.bool) ?? .null,
            "path": .array(node.path.map { .int(Int64($0)) }),
        ]
        if let strictMasks {
            let withheld: [String: JSONValue] = ["redacted": .bool(true), "path": object["path"] ?? .null]
            if attributes.queryFields?["redacted"] == .bool(true) {
                var secure = withheld
                for key in ["value", "title", "description", "help", "placeholder", "selected_text"] {
                    secure[key] = .string("[REDACTED:secure_field]")
                }
                return secure
            }
            guard let dataRoot, let frame = attributes.frame, frame.w > 0, frame.h > 0,
                  [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite),
                  !strictSecretField(attributes, fieldHints: []), attributes.attributeGaps.isEmpty, !attributes.labelUnreadable,
                  !strictMasks.contains(where: {
                      MacScreenViewGeometry(bounds: $0, pixelWidth: 1, pixelHeight: 1).intersects(frame)
                  }) else { return withheld }
            object.merge(attributes.queryFields ?? [:]) { original, _ in original }
            object["subrole"] = attributes.subrole.map(JSONValue.string)
            object["value"] = attributes.value.map(JSONValue.string)
            object["selected"] = attributes.selected.map(JSONValue.bool)
            object["frame"] = frame.toJSON()
            var readable = true
            for (key, field) in object {
                guard case .string(let raw) = field else { continue }
                guard raw.utf8.prefix(16_385).count <= 16_384, scrub(raw) == raw, readable,
                      (try? protectedPath(raw, dataRoot: dataRoot)) == false,
                      case .string(let text) = redactedLegendString(
                          raw, valueChars: valueChars, under: key == "title" ? nil : attributes.title,
                          caption: context.caption(for: raw, of: node)) else {
                    readable = false
                    continue
                }
                object[key] = .string(text)
            }
            object["redacted"] = .bool(false)
            return readable ? object : withheld
        }
        if !attributes.attributeGaps.isEmpty {
            object["attribute_gaps"] = .array(attributes.attributeGaps.map(JSONValue.string))
        }
        if attributes.labelUnreadable { object["label_source"] = .string("unreadable") }
        if let reason = attributes.actionsUnreadable {
            object["actions_unreadable"] = .string(reason)
        } else {
            object["actions"] = .array(attributes.actions.map { .string($0) })
        }
        if let subrole = attributes.subrole { object["subrole"] = .string(subrole) }
        if let selected = attributes.selected { object["selected"] = .bool(selected) }
        if let state = attributes.state { object["state"] = .string(state) }
        if let frame = attributes.frame { object["frame"] = frame.toJSON() }
        if let summary = attributes.listSummary { object["list_summary"] = .string(summary) }
        let text = redactedNodeText(node, valueChars: valueChars, context: context)
        object["title"] = text.title
        object["value"] = text.value
        return object
    }

    static func redactedNodeText(_ node: MacAXNode, valueChars: Int, context: NodeSecretContext) -> (title: JSONValue?, value: JSONValue?) {
        let title = node.attributes.title.map { redactedLegendString($0, valueChars: valueChars, caption: context.caption(for: $0, of: node)) }
        return (title, redactedNodeValue(node.attributes, valueChars: valueChars, caption: context.caption(at: node.path)))
    }

    static func redactedNodeValue(
        _ attributes: MacAXAttributes, valueChars: Int = MacAXLimits.hardValueChars,
        caption: CaptionKinds, inferredCaption: String? = nil
    ) -> JSONValue? {
        guard let value = attributes.value else { return nil }
        if withholdsValue(attributes, inferredCaption: inferredCaption) {
            return MacInjectionResultRedaction.redactedSecret(value)
        }
        return redactedLegendString(value, valueChars: valueChars, under: attributes.title,
                                    caption: caption.merged(with: CaptionKinds(caption: inferredCaption)))
    }
    static func withholdsValue(_ attributes: MacAXAttributes, inferredCaption: String? = nil) -> Bool {
        guard let value = attributes.value else { return false }
        let editable = ["AXTextField", "AXTextArea", "AXComboBox"].contains(attributes.role)
        let secrecyUnread = (editable && attributes.labelUnreadable) || attributes.attributeGaps.contains { gap in
            [kAXTitleAttribute, "caption read"].contains { gap.hasPrefix($0 + ":") }
                || (editable && gap.hasPrefix(kAXSubroleAttribute + ":"))
                || (gap.hasPrefix(kAXDescriptionAttribute + ":") && couldBeCaptionedSecret(value))
        }
        return secrecyUnread || MacScreenViewBuilder.isSecretField(
            role: attributes.role, subrole: attributes.subrole, label: attributes.title
        ) || inferredCaption.map {
            MacScreenViewBuilder.isSecretField(role: attributes.role, subrole: attributes.subrole, label: $0)
        } == true
    }
    public static func redactedNodesJSON(
        _ nodes: [MacAXNode],
        valueChars: Int = MacAXLimits.hardValueChars
    ) -> [JSONValue] {
        let context = nodeSecretContext(nodes)
        return nodes.map { .object(redactedNodeFields($0, valueChars: valueChars, context: context)) }
    }
    static func captionWords(_ raw: String) -> String {
        let words = raw.lowercased().split { !$0.isLetter && !$0.isNumber }
        return " " + words.joined(separator: " ") + " "
    }
    static func captionContainsWord(_ normalized: String, anyOf tokens: [String]) -> Bool {
        tokens.contains { token in
            let needle = captionWords(token)
            guard needle.count > 2 else { return false }
            return normalized.contains(needle)
        }
    }
    static func isStrictAncestor(_ ancestor: [Int], of path: [Int]) -> Bool {
        guard !ancestor.isEmpty, ancestor.count < path.count else { return false }
        for (index, component) in ancestor.enumerated() where path[index] != component {
            return false
        }
        return true
    }
}
