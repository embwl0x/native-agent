import Foundation
// Blueprint: | `CognitiveSubstrate+CapsuleCadence.swift` | `CognitiveSubstrate`: fingerprint cadence and the Since gap cue |

extension CognitiveSubstrate {
    static let cadenceExemptCapsuleSurface = "reflection"

    func feelingShift(
        for words: [(axis: String, word: String)],
        where canSpeak: (String) -> Bool,
        presentationState: inout CognitiveCapsulePresentationState
    ) -> String? {
        var changed: [String] = []
        if let previous = presentationState.fingerprintFamily, let prior = Self.feelingFingerprintWords(previous) {
            changed = words.compactMap { value in
                prior[value.axis].map { $0 != value.word } == true && canSpeak(value.word) ? value.word : nil
            }
        }
        presentationState.fingerprintFamily = words.isEmpty ? nil : words.map { $0.axis + ":" + $0.word }.joined(separator: "|")
        return changed.isEmpty ? nil : "My feeling has shifted: \(changed.joined(separator: ", "))."
    }

    static func feelingFingerprintWords(_ family: String) -> [String: String]? {
        guard !family.isEmpty, family.count <= 512 else { return nil }
        var words: [String: String] = [:]
        for entry in family.split(separator: "|", omittingEmptySubsequences: false) {
            let pair = entry.split(separator: ":", omittingEmptySubsequences: false)
            guard pair.count == 2, pair.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isNewline) }) else { return nil }
            let axis = String(pair[0])
            guard words[axis] == nil else { return nil }
            words[axis] = String(pair[1])
        }
        return words
    }

    static func mergeFeelingFingerprints(saved: String?, delivered: String?) -> String? {
        guard let delivered else { return saved }
        guard let saved, let prior = feelingFingerprintWords(saved), let latest = feelingFingerprintWords(delivered) else { return delivered }
        let merged = prior.merging(latest) { _, word in word }
        return merged.sorted { $0.key < $1.key }.map { $0.key + ":" + $0.value }.joined(separator: "|")
    }


    func feltSessionBridgeLine(
        from read: CognitiveFrozenRead,
        presentationState: inout CognitiveCapsulePresentationState,
        fromUser: Bool,
        previousUserTurn: Date?,
        usualQuiet: TimeInterval,
        gapItems: [String]?
    ) -> String? {
        guard read.configuration.enabled, fromUser else { return nil }
        let now = read.fixedAt
        let dyn = read.personalityDynamics
        let opened = Self.sinceGapOpened(presentationState, previousUserTurn: previousUserTurn, usualQuiet: usualQuiet, dynamics: dyn, at: now)
        presentationState.owedSinceGap = nil
        guard let opened, let all = gapItems, !all.isEmpty else { return nil }
        let shown = all.prefix(3).joined(separator: "; ")
            + (all.count > 3 ? " (+\(all.count - 3) more)" : "")
        let line = capsuleLineText(
            "- Since: \(userAddress) was away \(Self.sinceGapPhrase(now.timeIntervalSince(opened)));"
                + " meanwhile \(shown).",
            maxCharacters: 320)
        guard line.hasPrefix("- Since:") else { return nil }
        presentationState.lastSessionBridgeAt = opened
        presentationState.owedSinceGap = opened
        return line
    }

}
