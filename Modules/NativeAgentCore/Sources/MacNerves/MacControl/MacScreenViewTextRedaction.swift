import ApplicationServices
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `MacScreenViewTextRedaction.swift` | Shared AX field, legend and caption redaction decisions |

public enum MacScreenViewTextRedaction {
    /// Field names bypass prose caption-length and code-disqualifier limits.
    public static let secretFieldLabelTokens: [String] = [
        "password", "passcode", "passphrase", "secret", "api key", "api-key",
        "token", "pin code", "security code", "2fa", "one-time code",
    ]
    /// Only short labels may caption secrets; sentence bodies cannot.
    public static let secretLabelTokens = secretFieldLabelTokens.filter {
        $0 != "pin code" && $0 != "one-time code"
    } + [
        "two-factor", "two factor", "one-time", "one time", "otp", "apikey",
        "recovery", "verification code",
        "auth code", "authentication code", "access key", "private key",
        "pin", "code",
        "cvv", "cvc", "csc", "card verification", "card security",
        "seed phrase", "recovery phrase", "seed words", "recovery words",
        "mnemonic", "backup phrase", "secret phrase", "card number",
    ]
    /// Only specific card-verification labels justify masking short three- or four-digit values; code disqualifiers do not apply.
    public static let cardVerificationLabelTokens: [String] = [
        "cvv", "cvc", "csc", "cvv2", "cid",
        "security code", "card verification", "card security",
    ]
    public static let seedPhraseLabelTokens: [String] = [
        "seed phrase", "recovery phrase", "seed words", "recovery words",
        "mnemonic", "backup phrase", "secret phrase", "secret recovery phrase",
    ]
    /// Function words guard unlabeled prose from seed-phrase masking; labeled phrases still qualify regardless of this list.
    public static let proseFunctionWords: Set<String> = [
        "the", "and", "that", "this", "with", "for", "are", "was", "not",
        "but", "have", "from", "they", "his", "her", "has", "had", "were",
        "been", "will", "can", "out", "how", "why", "when", "what", "who",
        "which", "there", "here", "then", "than", "into", "just", "like",
        "some", "more", "most", "only", "very", "after", "before", "because",
        "them", "him", "your", "our", "their", "its", "would", "could",
        "should", "said", "says", "our", "you",
    ]
    /// Qualified zip, area, promo and error codes are not secrets; bare code needs this disqualifier guard.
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
    /// Match the legend’s label-inference reach so both channels judge nearby captions consistently.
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
            // Short tokens such as cid and cvc need word boundaries to avoid matching inside unrelated words.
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
    /// Three- or four-digit values require a card-verification caption; unlabeled digits may be ordinary quantities.
    static func isShortCodeValue(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3, text.count <= 4 else { return false }
        return text.allSatisfy { $0.isNumber }
    }
    public static func looksLikeSecretLabel(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty, text.count <= maxLabelChars else { return false }
        guard secretLabelTokens.contains(where: { text.contains($0) }) else { return false }
        // Disqualify only bare code matches; other secret-label tokens remain unambiguous independently.
        let matchedOnlyCode = !secretLabelTokens.contains {
            $0 != "code" && $0 != "pin" && text.contains($0)
        }
        if matchedOnlyCode, codeDisqualifiers.contains(where: { text.contains($0) }) {
            return false
        }
        return true
    }
    public static func applied(
        to items: [MacScreenViewBuilder.VisibleText],
        paths: [[Int]] = [],
        context: NodeSecretContext
    ) -> [MacScreenViewBuilder.VisibleText] {
        return items.enumerated().map { index, item in
            let enclosing = index < paths.count
                ? enclosingKinds(forNodeAt: item.frame, path: paths[index], among: context.enclosingCaptions) : .none
            let verdict = redactedNodeString(item.text, valueChars: .max, frame: item.frame,
                under: nil, enclosing: enclosing, context: context)
            guard case .object(let object) = verdict, case .string(let reason)? = object["reason"] else { return item }
            return MacScreenViewBuilder.VisibleText(text: item.text, frame: item.frame, redactionReason: reason)
        }
    }
    /// Legend labels need the same standalone secret checks as prose. Values additionally use their own label and enclosing groups, so short captioned CVVs
    /// cannot escape through the legend.
    public static func redactedLegendString(
        _ text: String,
        valueChars: Int,
        under label: String? = nil,
        enclosing: EnclosingCaptionKinds = .none
    ) -> JSONValue {
        if let reason = standaloneSecretReason(text) {
            return redactedText(text, reason: reason)
        }
        if let reason = enclosingSecretReason(text, kinds: enclosing) {
            return redactedText(text, reason: reason)
        }
        if let label {
            if isCardVerificationLabel(label), isShortCodeValue(text) {
                return redactedText(text, reason: "labeled_cvv")
            }
            if isSeedPhraseLabel(label), isRecoveryPhrase(text, labeled: true) {
                return redactedText(text, reason: "labeled_recovery_phrase")
            }
            if looksLikeSecretLabel(label), isLabeledSecretValue(text) {
                return redactedText(text, reason: "labeled_secret_nearby")
            }
        }
        return .string(MacAccessibilityReader.truncate(text, to: valueChars))
    }
    public static func redactedElementJSON(
        _ value: JSONValue,
        valueChars: Int = MacAXLimits.hardValueChars,
        under caption: String? = nil,
        enclosing: EnclosingCaptionKinds = .none
    ) -> JSONValue {
        guard case .object(var object) = value else { return value }
        let nameKeys = ["label", "title"]
        var label = caption
        for key in nameKeys {
            guard case .string(let raw)? = object[key] else { continue }
            label = label ?? raw
            object[key] = redactedLegendString(raw, valueChars: valueChars, enclosing: enclosing)
        }
        if case .string(let raw)? = object["value"] {
            object["value"] = redactedLegendString(raw, valueChars: valueChars, under: label, enclosing: enclosing)
        }
        return .object(object)
    }
    public struct NodeSecretContext: Sendable {
        public let secretLabelFrames: [MacAXFrame]
        public let cvvLabelFrames: [MacAXFrame]
        public let seedLabelFrames: [MacAXFrame]
        public let enclosingCaptions: [EnclosingCaption]
        public init(
            secretLabelFrames: [MacAXFrame],
            cvvLabelFrames: [MacAXFrame],
            seedLabelFrames: [MacAXFrame],
            enclosingCaptions: [EnclosingCaption] = []
        ) {
            self.secretLabelFrames = secretLabelFrames
            self.cvvLabelFrames = cvvLabelFrames
            self.seedLabelFrames = seedLabelFrames
            self.enclosingCaptions = enclosingCaptions
        }
        public static let empty = NodeSecretContext(
            secretLabelFrames: [], cvvLabelFrames: [], seedLabelFrames: []
        )
    }
    /// Build captions from the whole snapshot; a find query may omit the label that protects its matched value.
    public static func nodeSecretContext(_ nodes: [MacAXNode]) -> NodeSecretContext {
        var secret: [MacAXFrame] = []
        var cvv: [MacAXFrame] = []
        var seed: [MacAXFrame] = []
        for node in nodes {
            guard let frame = node.attributes.frame else { continue }
            if node.attributes.queryFields?["redacted"] == .bool(true) {
                secret.append(frame)
                cvv.append(frame)
                seed.append(frame)
                continue
            }
            for candidate in [node.attributes.title, node.attributes.value].compactMap({ $0 }) {
                if looksLikeSecretLabel(candidate) { secret.append(frame) }
                if isCardVerificationLabel(candidate) { cvv.append(frame) }
                if isSeedPhraseLabel(candidate) { seed.append(frame) }
            }
        }
        return NodeSecretContext(
            secretLabelFrames: secret,
            cvvLabelFrames: cvv,
            seedLabelFrames: seed,
            enclosingCaptions: enclosingCaptions(nodes)
        )
    }
    static func redactedNodeString(
        _ text: String,
        valueChars: Int,
        frame: MacAXFrame?,
        under label: String?,
        enclosing: EnclosingCaptionKinds = .none,
        context: NodeSecretContext
    ) -> JSONValue {
        let redacted = redactedLegendString(text, valueChars: valueChars, under: label, enclosing: enclosing)
        guard case .string = redacted else { return redacted }
        if let frame {
            func near(_ frames: [MacAXFrame]) -> Bool {
                frames.contains { $0 != frame && labelDistance($0, forValueAt: frame, proximity: proximityPoints) != nil }
            }
            if isShortCodeValue(text), near(context.cvvLabelFrames) {
                return redactedText(text, reason: "labeled_cvv")
            }
            if isRecoveryPhrase(text, labeled: true), near(context.seedLabelFrames) {
                return redactedText(text, reason: "labeled_recovery_phrase")
            }
            if isLabeledSecretValue(text), near(context.secretLabelFrames) {
                return redactedText(text, reason: "labeled_secret_nearby")
            }
        }
        return redacted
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
            let enclosing = enclosingKinds(forNodeAt: frame, path: node.path, among: context.enclosingCaptions)
            var readable = true
            for (key, field) in object {
                guard case .string(let raw) = field else { continue }
                guard raw.utf8.prefix(16_385).count <= 16_384, scrub(raw) == raw, readable,
                      (try? protectedPath(raw, dataRoot: dataRoot)) == false,
                      case .string(let text) = redactedNodeString(
                          raw, valueChars: valueChars, frame: frame, under: key == "title" ? nil : attributes.title,
                          enclosing: enclosing, context: context) else {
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
        let frame = node.attributes.frame
        let enclosing = enclosingKinds(
            forNodeAt: frame,
            path: node.path,
            among: context.enclosingCaptions
        )
        if let title = node.attributes.title {
            object["title"] = redactedNodeString(
                title,
                valueChars: valueChars,
                frame: frame,
                under: nil,
                enclosing: enclosing,
                context: context
            )
        }
        if let value = node.attributes.value {
            // Unreadable secrecy evidence cannot establish a non-secret value; withhold it.
            let editable = ["AXTextField", "AXTextArea", "AXComboBox"].contains(node.attributes.role)
            let secrecyUnread = node.attributes.attributeGaps.contains { gap in
                [kAXTitleAttribute, "caption read"].contains { gap.hasPrefix($0 + ":") }
                    || (editable && gap.hasPrefix(kAXSubroleAttribute + ":"))
                    // An unread description could only caption a secret that looks like one; prose cannot be a key.
                    || (gap.hasPrefix(kAXDescriptionAttribute + ":") && couldBeCaptionedSecret(value))
            }
            object["value"] = secrecyUnread || MacScreenViewBuilder.isSecretField(
                role: node.attributes.role,
                subrole: node.attributes.subrole,
                label: node.attributes.title
            ) ? MacInjectionResultRedaction.redactedSecret(value) : redactedNodeString(
                value,
                valueChars: valueChars,
                frame: frame,
                under: node.attributes.title,
                enclosing: enclosing,
                context: context
            )
        }
        return object
    }
    public static func redactedNodesJSON(
        _ nodes: [MacAXNode],
        valueChars: Int = MacAXLimits.hardValueChars
    ) -> [JSONValue] {
        let context = nodeSecretContext(nodes)
        return nodes.map { .object(redactedNodeFields($0, valueChars: valueChars, context: context)) }
    }
    /// Enclosing captions require secret words, not substrings, and a secret-shaped value; ordinary groups and buttons remain legible. Exclude the root window
    /// because it encloses everything; its title receives standalone redaction instead.
    public struct EnclosingCaptionKinds: Sendable, Equatable {
        public let secret: Bool
        public let cvv: Bool
        public let seed: Bool
        public init(secret: Bool = false, cvv: Bool = false, seed: Bool = false) {
            self.secret = secret
            self.cvv = cvv
            self.seed = seed
        }
        public var any: Bool { secret || cvv || seed }
        public static let none = EnclosingCaptionKinds()
        public func merged(with other: EnclosingCaptionKinds) -> EnclosingCaptionKinds {
            EnclosingCaptionKinds(
                secret: secret || other.secret,
                cvv: cvv || other.cvv,
                seed: seed || other.seed
            )
        }
    }
    /// Require a path ancestor as well as frame containment so unrelated overlapping backdrops cannot caption controls.
    public struct EnclosingCaption: Sendable, Equatable {
        public let frame: MacAXFrame
        public let path: [Int]
        public let kinds: EnclosingCaptionKinds
        public init(frame: MacAXFrame, path: [Int], kinds: EnclosingCaptionKinds) {
            self.frame = frame
            self.path = path
            self.kinds = kinds
        }
    }
    /// Normalize word boundaries on both sides so multiword secret names match punctuation without matching pin inside Shipping.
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
    public static func enclosingCaptionKinds(forCaption raw: String) -> EnclosingCaptionKinds {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxLabelChars else { return .none }
        let normalized = captionWords(text)
        let cvv = captionContainsWord(normalized, anyOf: cardVerificationLabelTokens)
        let seed = captionContainsWord(normalized, anyOf: seedPhraseLabelTokens)
        var secret = captionContainsWord(normalized, anyOf: secretLabelTokens)
        if secret {
            let matchedOnlyCode = !secretLabelTokens.contains {
                $0 != "code" && $0 != "pin"
                    && captionContainsWord(normalized, anyOf: [$0])
            }
            if matchedOnlyCode,
               codeDisqualifiers.contains(where: { text.lowercased().contains($0) }) {
                secret = false
            }
        }
        return EnclosingCaptionKinds(secret: secret, cvv: cvv, seed: seed)
    }
    /// Build enclosing captions from the whole snapshot because find may match a field without its protecting group.
    public static func enclosingCaptions(_ nodes: [MacAXNode]) -> [EnclosingCaption] {
        var captions: [EnclosingCaption] = []
        for node in nodes {
            // Exclude the root because it encloses the entire window.
            guard !node.path.isEmpty else { continue }
            guard let frame = node.attributes.frame, frame.w > 0, frame.h > 0 else { continue }
            guard let title = node.attributes.title else { continue }
            let kinds = enclosingCaptionKinds(forCaption: title)
            guard kinds.any else { continue }
            captions.append(EnclosingCaption(frame: frame, path: node.path, kinds: kinds))
        }
        return captions
    }
    /// Require both strict path ancestry and frame containment: AX subtrees can outlive their visible boxes.
    public static func enclosingKinds(
        forNodeAt frame: MacAXFrame?,
        path: [Int],
        among captions: [EnclosingCaption]
    ) -> EnclosingCaptionKinds {
        guard let frame, frame.w > 0, frame.h > 0, !captions.isEmpty else { return .none }
        var kinds = EnclosingCaptionKinds.none
        for caption in captions where isStrictAncestor(caption.path, of: path) {
            guard frameContains(caption.frame, frame) else { continue }
            kinds = kinds.merged(with: caption.kinds)
        }
        return kinds
    }
    static func isStrictAncestor(_ ancestor: [Int], of path: [Int]) -> Bool {
        guard !ancestor.isEmpty, ancestor.count < path.count else { return false }
        for (index, component) in ancestor.enumerated() where path[index] != component {
            return false
        }
        return true
    }
    static func frameContains(_ outer: MacAXFrame, _ inner: MacAXFrame) -> Bool {
        let slack = 1.0
        return outer.x <= inner.x + slack
            && outer.y <= inner.y + slack
            && outer.x + outer.w >= inner.x + inner.w - slack
            && outer.y + outer.h >= inner.y + inner.h - slack
    }
    static func enclosingSecretReason(_ text: String, kinds: EnclosingCaptionKinds) -> String? {
        guard kinds.any else { return nil }
        if kinds.cvv, isShortCodeValue(text) { return "enclosing_cvv" }
        if kinds.seed, isRecoveryPhrase(text, labeled: true) {
            return "enclosing_recovery_phrase"
        }
        if kinds.secret, looksLikeRedactableValue(text) { return "enclosing_secret_caption" }
        return nil
    }
}
