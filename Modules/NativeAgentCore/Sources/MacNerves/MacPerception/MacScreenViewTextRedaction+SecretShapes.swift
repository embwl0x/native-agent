import Foundation
// Blueprint: | `MacScreenViewTextRedaction+SecretShapes.swift` | Recognize opaque tokens, verification codes, cards and secret phrases |

extension MacScreenViewTextRedaction {
    static func couldBeCaptionedSecret(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count >= 4 && !text.contains(where: \.isWhitespace)
    }
    static func looksLikeRedactableValue(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 4, text.count <= maxValueChars else { return false }
        guard !text.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" }) else { return false }
        let hasDigit = text.contains { $0.isNumber }
        let allCaps = text.allSatisfy { !$0.isLowercase } && text.contains { $0.isLetter }
        return hasDigit || allCaps || text.count >= 12
    }
    static func isFilenameShapedToken(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2, text.count <= maxValueChars else { return false }
        guard text.hasPrefix(".") else { return false }
        guard !text.contains(where: { $0.isWhitespace }) else { return false }
        return text.dropFirst().allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_"
        }
    }
    static func isLabeledSecretValue(_ text: String) -> Bool {
        looksLikeRedactableValue(text) && !isFilenameShapedToken(text)
    }
    static func isMaskedRun(_ text: String) -> Bool {
        let masks: Set<Character> = ["•", "●", "*", "·", "∙", "◦", "⁕", "✱", "◍", "＊"]
        let stripped = text.filter { !$0.isWhitespace }
        guard stripped.count >= 4 else { return false }
        return stripped.allSatisfy { masks.contains($0) }
    }
    static func isOneTimeCode(_ text: String) -> Bool {
        guard text.count <= 12 else { return false }
        guard !text.contains(where: { $0.isLetter }) else { return false }
        let digits = text.filter { $0.isNumber }
        guard digits.count >= 6, digits.count <= 8 else { return false }
        let separators: Set<Character> = [" ", "-", "–", "—", "\u{00A0}"]
        return text.allSatisfy { $0.isNumber || separators.contains($0) }
    }
    static func inlineLabeledSecretReason(_ text: String) -> String? {
        guard text.count <= 200 else { return nil }
        for separator in [":", "=", "："] {
            guard let range = text.range(of: separator) else { continue }
            let label = String(text[text.startIndex..<range.lowerBound])
            let value = String(text[range.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            if isCardVerificationLabel(label), isShortCodeValue(value) {
                return "labeled_cvv"
            }
            if isSeedPhraseLabel(label), isRecoveryPhrase(value, labeled: true) {
                return "labeled_recovery_phrase"
            }
            guard looksLikeSecretLabel(label) else { continue }
            guard looksLikeRedactableValue(value)
                || isPaymentCardNumber(value)
                || isRecoveryPhrase(value, labeled: true) else { continue }
            return "labeled_inline_secret"
        }
        return nil
    }
    public static let labeledSeedMinWords = 6
    static func isPaymentCardNumber(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 32 else { return false }
        let separators: Set<Character> = [" ", "-", "–", "—", "\u{00A0}"]
        guard text.allSatisfy({ $0.isNumber || separators.contains($0) }) else { return false }
        let digits = text.filter { $0.isNumber }
        guard digits.count >= 13, digits.count <= 19 else { return false }
        return luhnValid(digits)
    }
    static func luhnValid(_ digits: String) -> Bool {
        var sum = 0
        var double = false
        for character in digits.reversed() {
            guard let value = character.wholeNumberValue else { return false }
            if double {
                let doubled = value * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += value
            }
            double.toggle()
        }
        return sum % 10 == 0
    }
    static func isRecoveryPhrase(_ raw: String, labeled: Bool = false) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 400 else { return false }
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard words.count >= (labeled ? labeledSeedMinWords : 12) else { return false }
        for word in words {
            guard word.count >= 3, word.count <= 8 else { return false }
            guard word.allSatisfy({ $0.isLetter && $0.isLowercase }) else { return false }
            if !labeled, proseFunctionWords.contains(word) { return false }
        }
        return true
    }
    static func isBase64Token(_ text: String) -> Bool {
        guard text.count >= 20, text.count <= maxValueChars else { return false }
        guard !text.contains(where: { $0.isWhitespace }) else { return false }
        guard !text.contains("."), !text.contains(":") else { return false }
        let markers: Set<Character> = ["+", "/", "="]
        let allowed = text.allSatisfy {
            $0.isLetter || $0.isNumber || markers.contains($0) || $0 == "-" || $0 == "_"
        }
        guard allowed else { return false }
        guard text.contains(where: { markers.contains($0) }) else { return false }
        guard text.contains(where: { $0.isUppercase }),
              text.contains(where: { $0.isLowercase }),
              text.contains(where: { $0.isNumber }) else { return false }
        guard longestSameCaseRun(text) <= 5 else { return false }
        return shannonEntropyBitsPerCharacter(text) >= 3.5
    }
    static func longestSameCaseRun(_ text: String) -> Int {
        var best = 0
        var current = 0
        var previous: Bool?
        for character in text {
            guard character.isLetter else {
                current = 0
                previous = nil
                continue
            }
            let upper = character.isUppercase
            if upper == previous { current += 1 } else { current = 1; previous = upper }
            best = max(best, current)
        }
        return best
    }
    static func shannonEntropyBitsPerCharacter(_ text: String) -> Double {
        guard !text.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for character in text { counts[character, default: 0] += 1 }
        let total = Double(text.count)
        return counts.values.reduce(0.0) { partial, count in
            let probability = Double(count) / total
            return partial - probability * log2(probability)
        }
    }
    static func isHighEntropyToken(_ text: String) -> Bool {
        guard !text.contains(where: { $0.isWhitespace }) else { return false }
        let allowed = text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
        guard allowed else { return false }
        let lowered = text.lowercased()
        if knownSecretPrefixes.contains(where: { lowered.hasPrefix($0) }), text.count >= 12 {
            return true
        }
        guard text.count <= maxValueChars else { return false }
        guard text.count >= 20 else { return false }
        guard !text.contains(".") else { return false }
        let hasDigit = text.contains { $0.isNumber }
        let hasLetter = text.contains { $0.isLetter }
        guard hasDigit, hasLetter else { return false }
        guard !looksLikeCamelCaseIdentifier(text) else { return false }
        return Set(text).count >= 10
    }
    static func looksLikeCamelCaseIdentifier(_ text: String) -> Bool {
        var segments: [String] = []
        var current = ""
        for character in text {
            if character.isUppercase, !current.isEmpty {
                segments.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { segments.append(current) }
        guard segments.count >= 3 else { return false }
        return segments.allSatisfy { segment in
            let letters = segment.prefix { $0.isLetter }
            guard letters.count >= 3 else { return false }
            return segment.dropFirst(letters.count).allSatisfy { $0.isNumber }
        }
    }
}
