import Foundation
import NativeAgentCore

// Blueprint: | `CognitiveSubstrate+Continuity.swift` | `CognitiveSubstrate`: dream and gap candidates for the single felt slot |

public struct CognitiveDreamTheme: Sendable, Equatable {
    public let id: String
    public let text: String
    public let score: Double

    public init(id: String, text: String, score: Double) {
        self.id = id
        self.text = text
        self.score = score
    }
}

extension CognitiveSubstrate {
    static let dreamThemeCooldown: TimeInterval = 3 * 3_600
    static let dreamThemeRepeatWindow: TimeInterval = 72 * 3_600
    static let dreamThemeMinimumTerms = 2


    static func dreamThemeCadenceAllows(_ ledger: [String: Date], at now: Date) -> Bool {
        guard let last = ledger.values.max() else { return true }
        return now.timeIntervalSince(last) >= dreamThemeCooldown
    }

    func dreamThemeCue(
        for request: CognitiveCapsuleRequest,
        from read: CognitiveFrozenRead,
        unreadable: inout [String]
    ) async -> CognitiveDreamTheme? {
        guard read.configuration.enabled,
              read.configuration.capsuleInjectionEnabled,
              request.mode == .inject,
              request.resolvedTurnKind == .live,
              Self.dreamThemeCadenceAllows(
                read.capsulePresentationState.dreamThemeSurfaced, at: read.fixedAt) else { return nil }
        let terms = Self.associationTerms(in: request.userMessage)
        guard terms.count >= Self.dreamThemeMinimumTerms else { return nil }
        let spent = Set(read.capsulePresentationState.dreamThemeSurfaced
            .filter { read.fixedAt.timeIntervalSince($0.value) < Self.dreamThemeRepeatWindow }.keys)
        let themes = await dependencies.dreamThemes(request.userMessage, spent)
        unreadable += themes.unreadable
        let residues = themes.value
        let live = capsulePresentationState.dreamThemeSurfaced
        guard !residues.isEmpty, Self.dreamThemeCadenceAllows(live, at: read.fixedAt) else { return nil }
        return residues
            .filter { !isSuppressed("dream:" + $0.id, messageTerms: terms) }
            .filter { residue in
                live[residue.id].map { read.fixedAt.timeIntervalSince($0) >= Self.dreamThemeRepeatWindow } ?? true
            }
            .max { $0.score != $1.score ? $0.score < $1.score : $0.id > $1.id }
    }

    func dreamCapsuleLine(for residue: CognitiveDreamTheme) -> String? {
        let text = capsuleLineText(residue.text, maxCharacters: 120)
        guard text.count >= 8 else { return nil }
        let line = "- Dream: last night's dream kept circling \"\(text)\""
            + " (an association from a dream, not something that happened)"
        return line
    }


    static func sinceGapOpened(
        _ state: CognitiveCapsulePresentationState,
        previousUserTurn: Date?,
        usualQuiet: TimeInterval,
        dynamics dyn: PersonalityDynamicsConfiguration,
        at now: Date
    ) -> Date? {
        if let owed = state.owedSinceGap { return owed }
        let gap = dyn.sessionBridgeGapHours * 3_600
        guard gap > 0, let last = previousUserTurn,
              now.timeIntervalSince(last) - usualQuiet >= gap else { return nil }
        if state.lastSessionBridgeAt == last { return nil }
        return last
    }

    func sinceGapItems(
        for request: CognitiveCapsuleRequest,
        from read: CognitiveFrozenRead,
        unreadable: inout [String]
    ) async -> [String]? {
        guard read.configuration.enabled,
              read.configuration.capsuleInjectionEnabled,
              request.mode == .inject,
              request.resolvedTurnKind == .live,
              request.fromUser,
              let opened = Self.sinceGapOpened(
                read.capsulePresentationState, previousUserTurn: request.previousUserTurnAt,
                usualQuiet: request.usualQuietSincePreviousUserTurn, dynamics: read.personalityDynamics, at: read.fixedAt) else { return nil }
        let gap = await dependencies.sinceGap(opened, read.fixedAt, request.surface)
        unreadable += gap.unreadable
        let moved = read.cares.flatMap(\.story)
            .filter { $0.moved != 0 && !$0.note.isEmpty && $0.at > opened && $0.at <= read.fixedAt }
            .max { $0.at < $1.at }
        return (moved.map { ["a moment: \"\(capsuleLineText($0.note, maxCharacters: 90))\""] } ?? []) + gap.value
    }

    static func unreadableCueLine(_ source: String) -> String {
        "- Unreadable just now: \(source). Nothing from it came to mind, which is not the same as nothing there."
    }

    static func sinceGapPhrase(_ elapsed: TimeInterval) -> String {
        let hours = (elapsed / 3_600).rounded() + 0
        guard hours >= 36 else { return String(format: "%.0f hours", hours) }
        let days = (elapsed / 86_400).rounded() + 0
        return days == 1 ? "a day" : String(format: "%.0f days", days)
    }
}
