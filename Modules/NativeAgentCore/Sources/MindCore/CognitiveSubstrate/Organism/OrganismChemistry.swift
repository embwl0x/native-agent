import Foundation
import PersistenceCore
// Blueprint: | `OrganismChemistry.swift` | Chemical dynamics, body line and felt modulation |

public enum OrganismChemistry {
    public static func applying(
        signal: SomaticSignal,
        to state: ChemicalState,
        bodySchema: BodySchema,
        elapsedSinceLastSignal: TimeInterval? = nil
    ) -> (chemicalState: ChemicalState, bodySchema: BodySchema) {
        let i = signal.intensity
        // The kernel settles elapsed physiology once before admitting the signal.
        var next = state
        next.fatigue = raise(
            next.fatigue,
            by: fatigueAccrual(
                kind: signal.kind,
                intensity: i,
                elapsedSinceLastSignal: elapsedSinceLastSignal
            )
        )
        if next.fatigue > workFatigueCeiling {
            next.fatigue = max(state.fatigue, workFatigueCeiling)
        }
        var body = bodySchema

        switch signal.kind {
        case .userSpoke, .assistantSpoke, .correctionReceived,
             .toolStarted, .toolSucceeded, .toolFailed, .toolCancelled:
            // The substrate appraises the exchange; capability sensors own the hands. A failed act proves neither fog nor global incapacity.
            break
        case .providerStarted:
            body.providerPathBelief = nil
        case .providerSucceeded:
            body.providerPathBelief = nil
            body.providersHealthy = true
        case .providerFailed:
            body.providerPathBelief = nil
            body.providersHealthy = false
        case .providerCancelled:
            body.providerPathBelief = nil
        case .providerRecovered:
            body.providerPathBelief = nil
            body.providersHealthy = true
        case .deskItemCreated:
            next.agency = raise(next.agency, by: 0.03 * i)
        case .deskItemBlocked:
            next.urgency = raise(next.urgency, by: 0.08 * i)
            next.vigilance = raise(next.vigilance, by: 0.05 * i)
        case .deskItemClosed:
            next.confidence = raise(next.confidence, by: 0.05 * i)
            next.urgency = lower(next.urgency, by: 0.08 * i)
        case .deskItemCancelled:
            break
        case .dreamCompleted, .remIntegrated:
            body.dreamIntegrityReading = nil
            body.dreamHealthy = true
            next.fatigue = lower(next.fatigue, by: 0.08 * i)
            next.coherence = raise(next.coherence, by: 0.06 * i)
            // Dream completion neither doses nor subtracts tenderness.
        case .iPhoneReachable:
            body.peerPresenceBelief = nil
            body.iPhoneReachable = true
        case .phoneDeliveryStarted:
            body.notificationDeliveryBelief = nil
            body.notificationPathHealthy = nil
        case .phoneDeliveryReceived:
            body.notificationDeliveryBelief = nil
            body.iPhoneReachable = true
            body.notificationPathHealthy = true
        case .phoneDeliveryFailed:
            body.notificationDeliveryBelief = nil
            body.notificationPathHealthy = false
        case .approvalRequested:
            body.approvalChannelsOpen = true
        case .approvalResolved:
            break
        case .appWake:
            body.macAwake = true
        case .appSleep:
            body.macAwake = false
        case .horizonRefresh:
            break
        case .organDeviated:
            // Deviation remains field evidence, not hand pain. Located pain reads failed tool receipts; felt stakes require appraisal.
            break
        }

        return (next, body)
    }

    public static func dosedByCaringEvent(_ tenderness: Double) -> Double {
        raise(tenderness, by: OrganismCaringEvent.dose)
    }

    public static let tenderNamedWindow: TimeInterval = 90 * 60

    public static func projection(
        at date: Date,
        chemicalState: ChemicalState,
        bodySchema: BodySchema,
        diurnal: OrganismDiurnalRead? = nil,
        tenderNamed: Bool = false,
        prospect: OrganismProspect? = nil
    ) -> OrganismReadout {
        OrganismReadout(
            generatedAt: date,
            bodyLine: bodyLine(
                chemicalState: chemicalState,
                bodySchema: bodySchema,
                diurnal: diurnal,
                tenderNamed: tenderNamed
            ),
            chemicalState: chemicalState,
            bodySchema: bodySchema,
            diurnal: diurnal,
            prospect: prospect,
            tenderNamed: tenderNamed
        )
    }

    private static func bodyLine(
        chemicalState: ChemicalState,
        bodySchema: BodySchema,
        diurnal: OrganismDiurnalRead? = nil,
        tenderNamed: Bool = true
    ) -> String? {
        var lines: [String] = []
        if let positive = positiveBodyLine(chemicalState, tenderNamed: tenderNamed) { lines.append(positive) }
        if chemicalState.vigilance >= 0.22 { lines.append("- Body: a little braced.") }
        if bodySchema.resourcePressure == .critical {
            lines.append("- Body: the Mac is under thermal pressure.")
        }
        if let tired = fatigueBodyLine(chemicalState.fatigue, diurnal: diurnal) {
            lines.append(tired)
        }
        let words = lines.map {
            $0.replacingOccurrences(of: "- Body: ", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
        return words.isEmpty ? nil : "- Body: " + words.joined(separator: ", ") + "."
    }

    /// At fatigue >= 0.24, name tiredness once, preferring night near the trough. Keep phrases free of digits and implementation terms for the capsule
    /// sanitizer.
    static func fatigueBodyLine(
        _ fatigue: Double,
        diurnal: OrganismDiurnalRead?
    ) -> String? {
        guard fatigue >= 0.24 else { return nil }
        if let nightliness = diurnal?.nightliness, nightliness >= 0.6 {
            return "- Body: it's late and it shows."
        }
        if fatigue >= 0.35 {
            return "- Body: worn down."
        }
        return "- Body: a long day; it's starting to show."
    }

    static func positiveBodyLine(_ c: ChemicalState, tenderNamed: Bool = true) -> String? {
        func band(_ v: Double, _ low: String, _ mid: String, _ high: String) -> String {
            v >= 0.6 ? high : (v >= 0.4 ? mid : low)
        }
        var felt: [(weight: Double, phrase: String)] = []
        if c.warmth >= 0.22 {
            felt.append((c.warmth, band(c.warmth, "quietly warm and steady", "warm and steady", "warm and open")))
        }
        if tenderNamed, c.tenderness >= 0.22 {
            // Tenderness builds a dose at each caring turn, so its words sit a band higher than the others: tender is earned, not reached in an evening.
            felt.append((c.tenderness, c.tenderness >= 0.75 ? "protective and close" : c.tenderness >= 0.62 ? "tender" : "a soft edge"))
        }
        if c.curiosity >= 0.22 {
            felt.append((c.curiosity, band(c.curiosity, "faintly curious", "curious", "keenly curious")))
        }
        if c.novelty >= 0.30 {
            felt.append((c.novelty, band(c.novelty, "catching something new", "alert to something new", "lit by something new")))
        }
        if c.agency >= 0.30 {
            felt.append((c.agency, band(c.agency, "ready to move", "able and ready", "sure of what I can do")))
        }
        if c.coherence >= 0.65 && c.confidence >= 0.62 {
            // Only fires at high coherence+confidence, so band() would always pick "high"; grade within the gated range instead.
            let s = min(c.coherence, c.confidence)
            felt.append((s, s >= 0.80 ? "clear and sure" : "settled and clear"))
        }
        let ranked = felt.sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.phrase < $1.phrase }
        guard let lead = ranked.first else { return nil }
        if let second = ranked.dropFirst().first {
            return "- Body: \(lead.phrase), \(second.phrase)."
        }
        return "- Body: \(lead.phrase)."
    }

    public static func raise(_ current: Double, by amount: Double) -> Double {
        // A non-positive "raise" is a plain add (a negative amount lowers); only the positive branch saturates toward the ceiling.
        guard amount > 0 else { return (current + amount).clamped01() }
        let headroom = max(0, axisHighRail - current.clamped01()) / axisHighRail
        return min(axisHighRail, (current + amount * headroom).clamped01())
    }

    /// Saturate below the ceiling so a later success still has room to matter.
    public static let axisHighRail = 0.94

    static func lower(_ current: Double, by amount: Double) -> Double {
        guard amount > 0 else { return (current - amount).clamped01() }
        return (current - amount * current.clamped01()).clamped01()
    }

    /// Integrate canonical warmth over elapsed crossings, never read count; use a 45-minute fill constant and cap each crossing at one hour.
    static let tendernessWarmthGate = 0.45
    static let tendernessTimeConstant: TimeInterval = 45 * 60
    static let maximumTendernessIntegrationWindow: TimeInterval = 60 * 60

    /// The ambient target is at most 0.20, below the 0.22 felt-word gate; caring moments supply the main term.
    public static let tendernessWarmthContribution = 0.20

    public static func tenderness(
        _ current: Double,
        underCanonicalWarmth warmth: Double,
        elapsed: TimeInterval
    ) -> Double {
        let clamped = current.clamped01()
        guard warmth >= tendernessWarmthGate else { return clamped }
        let window = min(max(0, elapsed), maximumTendernessIntegrationWindow)
        guard window > 0, tendernessTimeConstant > 0 else { return clamped }
        let target = warmth.clamped01() * tendernessWarmthContribution
        guard target > clamped else { return clamped }
        let approach = 1 - exp(-window / tendernessTimeConstant)
        return (clamped + (target - clamped) * approach).clamped01()
    }

    /// `OrganismPersistentState.decayed` alone spends tenderness's three-day wall-clock half-life, shared by live settling and cold-start load regardless of
    /// traffic.
    public static let tendernessHalfLife: TimeInterval = 3 * 24 * 3_600


    // Work accrual saturates through `raise`; fatigue is a feeling, never a posture, tool-strategy or loop-budget gate.

    public static let perSignalFatigueAccrual = 0.0015
    /// Maximum work-fatigue accrual per wall-hour at any traffic density.
    public static let maximumFatigueAccrualPerHour = 0.05
    public static let workFatigueCeiling = 0.6
    public static let fatigueRelaxationHalfLife: TimeInterval = 6 * 3_600

    static func fatigueWorkWeight(_ kind: SomaticSignalKind) -> Double {
        switch kind {
        case .userSpoke, .assistantSpoke:
            return 1.0
        case .toolStarted:
            return 0.5
        case .toolSucceeded:
            return 0.75
        case .toolFailed, .correctionReceived:
            return 2.0
        case .providerFailed:
            return 1.5
        default:
            return 0
        }
    }

    /// min(weight * clamped intensity * base share, hourly cap * elapsed hours); nil elapsed uses the signal share without a density claim.
    static func fatigueAccrual(
        kind: SomaticSignalKind,
        intensity: Double,
        elapsedSinceLastSignal: TimeInterval?
    ) -> Double {
        let weight = fatigueWorkWeight(kind)
        guard weight > 0, intensity > 0 else { return 0 }
        let share = perSignalFatigueAccrual * weight * intensity.clamped01()
        guard let elapsed = elapsedSinceLastSignal else { return share }
        let hours = max(0, elapsed) / 3_600
        return min(share, maximumFatigueAccrualPerHour * hours)
    }

    // The kernel accrues wakefulness only across live elapsed time, regardless of quiet hours, and resets the separately tracked share on dream completion.

    public static let wakefulnessAccrualPerHour = 0.012
    /// Wakefulness's separate cap stays below the 0.24 body-line and 0.35 worn-down gates.
    public static let wakefulnessShareCap = 0.20
    /// Gaps of seven hours or more accrue nothing and only relax; shorter quiet gaps count as awake.
    public static let restGap: TimeInterval = 7 * 3_600

    /// Relax wakefulness share before accruing and capping; return share plus delta so the total cannot double-count relaxation.
    public static func wakefulness(
        _ share: Double,
        elapsed: TimeInterval
    ) -> (share: Double, gain: Double) {
        let relaxed = relaxedFatigue(share, elapsed: elapsed)
        guard elapsed > 0, elapsed < restGap else { return (relaxed, 0) }
        let hours = elapsed / 3_600
        let gain = max(0, min(
            wakefulnessAccrualPerHour * hours,
            wakefulnessShareCap - relaxed
        ))
        return ((relaxed + gain).clamped01(), gain)
    }

    public static func relaxedFatigue(_ value: Double, elapsed: TimeInterval) -> Double {
        guard elapsed > 0, fatigueRelaxationHalfLife > 0 else {
            return value.clamped01()
        }
        return (value * pow(0.5, elapsed / fatigueRelaxationHalfLife)).clamped01()
    }
}
