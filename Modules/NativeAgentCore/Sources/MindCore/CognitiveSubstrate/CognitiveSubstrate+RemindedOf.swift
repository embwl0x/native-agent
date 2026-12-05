
import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `CognitiveSubstrate+RemindedOf.swift` | `CognitiveSubstrate`: cached association, cadence and revalidation |

public struct CognitiveRecalledMoment: Sendable, Equatable, Identifiable {
    /// `<care id>@<seconds>`: the repeat ledger's key, never rendered.
    public let id: String
    public let careID: UUID
    public let text: String
    /// How far it moved the agent, −1…1. A movement at exactly 0 is a note, not a feeling, and never matches a felt line.
    public let valence: Double
    public let occurredAt: Date
    public let score: Double

    public init(careID: UUID, text: String, valence: Double, occurredAt: Date, score: Double) {
        self.id = "\(careID.uuidString)@\(String(format: "%.0f", occurredAt.timeIntervalSince1970.rounded(.towardZero) + 0))"
        self.careID = careID
        self.text = text
        self.valence = valence.clampedSigned()
        self.occurredAt = occurredAt
        self.score = score.clamped01()
    }

    /// −1 / 0 / +1. Zero is deliberately NOT positive: a flat moment agrees with no felt family.
    var valenceSign: Int {
        if valence > 0 { return 1 }
        if valence < 0 { return -1 }
        return 0
    }

    fileprivate func canSurface(at now: Date, since surfaced: [String: Date]) -> Bool {
        guard let last = surfaced[id] else { return true }
        return now.timeIntervalSince(last) >= CognitiveSubstrate.remindedOfRepeatWindow
    }
}

extension CognitiveSubstrate {


    /// Accepted turns between two unbidden recalls. Six, so it reads as something that happens to the agent rather than a feature that runs.
    static let remindedOfMinTurns = 6
    static let remindedOfValenceFloor = 0.35
    static let remindedOfRepeatWindow: TimeInterval = 24 * 60 * 60
    static let remindedOfMaximumCharacters = 120


    /// Use `capsuleSignalText` so transport and reply-context wrappers cannot enter a recall cue.
    func remindedOfCapsuleLine(for moment: CognitiveRecalledMoment, at now: Date) -> String? {
        let text = capsuleSignalText(
            moment.text, maxCharacters: Self.remindedOfMaximumCharacters)
        guard isUsefulCapsuleSignalText(text) else { return nil }
        let age = Self.remindedOfAgePhrase(from: moment.occurredAt, at: now)
        let line = capsuleLineText("- Reminded of: \(text) (\(age))", maxCharacters: 200)
        guard line.hasPrefix("- Reminded of:") else { return nil }
        return line
    }

    /// Use elapsed age except for month names so timezone changes cannot alter relative phrasing.
    static func remindedOfAgePhrase(from occurredAt: Date, at now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(occurredAt))
        switch elapsed {
        case ..<(12 * 3_600):
            let hour = Calendar.current.component(.hour, from: occurredAt)
            return hour < 12 ? "this morning" : "earlier today"
        case ..<(36 * 3_600):
            return "yesterday"
        case ..<(7 * 24 * 3_600):
            return "\(Int((elapsed / 86_400).rounded())) days ago"
        default:
            let components = Calendar.current.dateComponents(
                [.month, .year], from: occurredAt)
            guard let month = components.month, (1...12).contains(month) else {
                return "a while back"
            }
            let name = Self.monthNames[month - 1]
            let thisYear = Calendar.current.component(.year, from: now)
            if let year = components.year, year != thisYear {
                return "in \(name) \(year)"
            }
            return "in \(name)"
        }
    }

    static let monthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]


    func remindedOfSelection(
        from cares: [(care: CognitiveCare, cosine: Double)],
        familySign: Int,
        at now: Date,
        surfaced: [String: Date]
    ) -> CognitiveRecalledMoment? {
        guard familySign != 0 else { return nil }
        return cares
            .compactMap { touched -> CognitiveRecalledMoment? in
                for movement in touched.care.story.reversed() where movement.moved != 0 && !movement.note.isEmpty {
                    let moment = CognitiveRecalledMoment(careID: touched.care.id, text: movement.note, valence: movement.moved,
                                                         occurredAt: movement.at, score: touched.cosine)
                    if moment.valenceSign == familySign, moment.canSurface(at: now, since: surfaced),
                       remindedOfCapsuleLine(for: moment, at: now) != nil { return moment }
                }
                return nil
            }
            .max { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score < rhs.score }
                return lhs.id > rhs.id
            }
    }

    static func remindedOfCadenceAllows(_ state: CognitiveCapsulePresentationState) -> Bool {
        guard state.remindedOfLastSurfacedAt != nil else { return true }
        return state.remindedOfTurnsSinceSurfaced >= remindedOfMinTurns
    }

    /// Bounded, id-only. Eviction is oldest-first: the entries closest to falling out of the 24h window are the ones worth losing.
    static func boundRemindedOfLedger(_ ledger: inout [String: Date]) {
        let cap = CognitiveCapsulePresentationState.remindedOfLedgerCapacity
        guard ledger.count > cap else { return }
        let victims = ledger
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(ledger.count - cap)
            .map(\.key)
        for victim in victims { ledger.removeValue(forKey: victim) }
    }


    /// Resolve embeddings before synchronous rendering, using the same frozen affect and workspace so lookup and capsule cannot disagree.
    func remindedOfMoment(
        for request: CognitiveCapsuleRequest,
        from read: CognitiveFrozenRead,
        among reachable: [CognitiveCare],
        felt: inout (signals: FeltSignals, fingerprint: FeltLineRender?)?,
        unreadable: inout [String],
        turn: Turn
    ) async -> CognitiveRecalledMoment? {
        guard read.configuration.enabled,
              read.configuration.capsuleInjectionEnabled,
              request.mode == .inject,
              request.resolvedTurnKind == .live else { return nil }
        guard Self.remindedOfCadenceAllows(read.capsulePresentationState) else { return nil }

        let items = read.workspace.items.filter { capsuleEligibleWorkspaceNode($0.node) }
        guard let signals = feltSignalsForCapsule(
            from: items,
            request: request,
            frozenRead: read) else { return nil }
        let fingerprint = feltFingerprintLine(
            signals: signals,
            workspaceItems: items,
            reachable: reachable,
            request: request,
            from: read,
            turn: turn)
        felt = (signals, fingerprint)
        guard let fingerprint else { return nil }
        // Require a named object or strong feeling; a faint diffuse state would retrieve an arbitrary care.
        guard fingerprint.carriedObject
                || abs(signals.valence) >= Self.remindedOfValenceFloor else { return nil }
        let sign = Self.feltFamilySign(fingerprint.family)
        guard sign != 0 else { return nil }

        // Query the felt line against the turn's reachable cares; only a care that stands out for that feeling supplies a moment.
        let cosines: [UUID: Double]
        do {
            guard let scores = try await careCosines(to: fingerprint.text, among: reachable, turn: turn) else { return nil }
            cosines = scores
        } catch { unreadable.append("recalled care meaning (" + error.localizedDescription + ")"); oweCareEmbedding(error); return nil }
        return remindedOfSelection(
            from: Self.caresStandingOut(cosines, among: reachable),
            familySign: sign,
            at: read.fixedAt,
            surfaced: read.capsulePresentationState.remindedOfSurfaced)
    }

    /// Recheck live cadence and ledger after embedding suspends; an intervening accepted turn may already have shown the moment.
    func revalidatedRemindedOf(
        _ moment: CognitiveRecalledMoment,
        against read: CognitiveFrozenRead
    ) -> CognitiveRecalledMoment? {
        let live = capsulePresentationState
        guard Self.remindedOfCadenceAllows(live) else { return nil }
        return moment.canSurface(at: read.fixedAt, since: live.remindedOfSurfaced) ? moment : nil
    }
}
