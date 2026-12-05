
import Foundation

// Blueprint: | `OrganismProspectiveAffect.swift` | `OrganismProspectiveAffect`: pure prediction/horizon chemistry projection |

public struct OrganismProspect: Sendable, Equatable {
    public var bracing = 0.0, dread = 0.0, lookingForward = 0.0, toward = 0.0, missShadow = 0.0
    var hasPending = false

    /// Bracing is learned from real misses; a horizon's sign is a guess by its kind, so a waiting approval or an open question counts half and cannot
    /// reach dread by itself.
    var feltDread: Double { min(1, bracing + dread * 0.5) }
    var anticipation: Double { min(1, lookingForward + toward) }
}

enum OrganismProspectiveAffect {


    /// Bound anticipation to an undertone on each axis so predictions cannot replace mood.
    static let maxDelta = 0.15
    static let anticipationWindow: TimeInterval = 10 * 60
    static let violationShadowHalfLife: TimeInterval = 20 * 60

    // Horizons use a wider window within the existing per-dimension budget, never a second allowance.

    static let horizonWindow: TimeInterval = OrganismHorizonRegister.maximumHorizon
    /// Keep horizon warmth weaker than curiosity so calendar anticipation cannot manufacture affection.
    static let horizonWarmthShare = 0.5

    /// Nearness reaches full weight when overdue; guessed valence selects looking forward or dread, never a measured outcome.
    static func horizonContribution(
        _ p: OrganismPrediction,
        at now: Date
    ) -> (toward: Double, dread: Double) {
        guard let horizon = p.horizon, horizon.peerJobID == nil else { return (0, 0) }
        let untilDue = p.dueAt.timeIntervalSince(now)
        let nearness = untilDue <= 0 ? 1.0 : max(0, 1 - untilDue / horizonWindow)
        guard nearness > 0 else { return (0, 0) }
        let magnitude = nearness * abs(horizon.valence)
        guard magnitude > 0 else { return (0, 0) }
        return horizon.valence > 0 ? (magnitude, 0) : (0, magnitude)
    }

    static func prospect(ledger: OrganismPredictionLedger, at now: Date) -> OrganismProspect {
        var read = OrganismProspect()
        read.missShadow = violationShadow(ledger, at: now)
        for p in ledger.predictions.values where p.status == .pending && carriesFeeling(p.kind) {
            read.hasPending = true
            let contribution = predictionBracingContribution(p, ledger: ledger, at: now)
            read.bracing += contribution.bracing
            read.lookingForward += contribution.lookingForward
            let horizon = horizonContribution(p, at: now)
            read.toward += horizon.toward
            read.dread += horizon.dread
        }
        read.bracing = min(1, read.bracing)
        read.lookingForward = min(1, read.lookingForward)
        read.toward = min(1, read.toward)
        read.dread = min(1, read.dread)
        return read
    }

    static func modulate(
        _ state: ChemicalState,
        ledger: OrganismPredictionLedger,
        at now: Date
    ) -> (state: ChemicalState, prospect: OrganismProspect) {
        let read = prospect(ledger: ledger, at: now)
        guard read.hasPending || read.missShadow > 0.01 else {
            return (state, read)
        }

        let bracing = min(1, read.bracing + read.missShadow)
        var out = state
        // Horizons share the per-axis budget; confidence and urgency remain operational so dread cannot become doubt about capability.
        out.vigilance = (out.vigilance + maxDelta * min(1, bracing + read.dread)).clamped01()
        out.confidence = (out.confidence - maxDelta * bracing * 0.7).clamped01()
        out.curiosity = (out.curiosity + maxDelta * read.anticipation).clamped01()
        out.urgency = (out.urgency + maxDelta * bracing * 0.5).clamped01()
        out.warmth = (out.warmth + maxDelta * horizonWarmthShare * read.toward).clampedSigned()
        return (out, read)
    }

    static func carriesFeeling(_ kind: OrganismPredictionKind) -> Bool {
        switch kind {
        case .toolCompletion, .providerCompletion, .phoneDelivery: return false
        case .approvalResolution, .workflowAdvance, .semanticExpectation: return true
        }
    }

    /// Projection-time anticipation and resolution-time relief share the same per-prediction contribution.
    static func predictionBracingContribution(
        _ p: OrganismPrediction,
        ledger: OrganismPredictionLedger,
        at now: Date
    ) -> (bracing: Double, lookingForward: Double) {
        // Horizon anticipation uses its seven-day rule alone; the operational ten-minute path would double-count and misread calendar evidence.
        guard p.horizon == nil else { return (0, 0) }
        let untilDue = p.dueAt.timeIntervalSince(now)
        let nearness = untilDue <= 0
            ? 1.0
            : max(0, 1 - untilDue / anticipationWindow)
        guard nearness > 0 else { return (0, 0) }
        let pathConfidence = pathConfidence(for: p.kind, in: ledger.bodyConfidence)
        let expectation = 0.5 * pathConfidence + 0.5 * p.confidence
        if expectation < 0.5 {
            return (nearness * (0.5 - expectation) * 2 * (0.6 + 0.4 * p.uncertainty), 0)
        }
        return (0, nearness * (expectation - 0.5) * 2 * 0.6)
    }

    /// The fading wariness a recent violation leaves behind — extracted so resolution-time relief includes the ambient dread, not just the prediction's own
    /// shortfall.
    static func violationShadow(_ ledger: OrganismPredictionLedger, at now: Date) -> Double {
        guard let lastViolation = ledger.lastFeltViolationAt else { return 0 }
        let age = max(0, now.timeIntervalSince(lastViolation))
        return 0.5 * pow(0.5, age / violationShadowHalfLife)
    }

    static func pathConfidence(
        for kind: OrganismPredictionKind,
        in confidence: OrganismBodyConfidence
    ) -> Double {
        switch kind {
        case .toolCompletion: return confidence.toolPath
        case .providerCompletion: return confidence.providerPath
        case .phoneDelivery: return confidence.phonePath
        case .approvalResolution: return confidence.approvalPath
        case .workflowAdvance: return confidence.workflowPath
        // A semantic expectation has no body path; its prior is even odds.
        case .semanticExpectation: return 0.5
        }
    }
}
