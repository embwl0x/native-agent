import Foundation

// Blueprint: | `OrganismProspectiveAffect.swift` | `OrganismProspectiveAffect`: pure prediction/horizon chemistry projection |

public struct OrganismProspect: Sendable, Equatable {
    public var bracing = 0.0, dread = 0.0, lookingForward = 0.0, toward = 0.0, missShadow = 0.0
    var hasPending = false

    var feltDread: Double { min(1, bracing + dread * 0.5) }
    var anticipation: Double { min(1, lookingForward + toward) }
}

enum OrganismProspectiveAffect {


    static let maxDelta = 0.15
    static let anticipationWindow: TimeInterval = 10 * 60
    static let violationShadowHalfLife: TimeInterval = 20 * 60

    static let horizonWindow: TimeInterval = OrganismHorizonRegister.maximumHorizon
    static let horizonWarmthShare = 0.5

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
            let contribution = predictionBracingContribution(p, ledger: ledger, at: now, readingReplyWindow: true)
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

    static func predictionBracingContribution(
        _ p: OrganismPrediction,
        ledger: OrganismPredictionLedger,
        at now: Date,
        readingReplyWindow: Bool = false
    ) -> (bracing: Double, lookingForward: Double) {
        guard p.horizon == nil else { return (0, 0) }
        let untilDue = p.dueAt.timeIntervalSince(now)
        let nearness = untilDue <= 0
            ? 1.0
            : max(0, 1 - untilDue / anticipationWindow)
        let pathConfidence = pathConfidence(for: p.kind, in: ledger.bodyConfidence)
        let expectation = 0.5 * pathConfidence + 0.5 * p.confidence
        if expectation < 0.5 {
            return (nearness * (0.5 - expectation) * 2 * (0.6 + 0.4 * p.uncertainty), 0)
        }
        let anticipation: Double
        if readingReplyWindow, p.kind == .semanticExpectation, p.semanticScope?.isUsable == true {
            let age = now.timeIntervalSince(p.createdAt)
            anticipation = (0...CognitiveSubstrate.pendingCompletionMaxAge).contains(age) ? 1 : 0
        } else {
            anticipation = nearness
        }
        return (0, anticipation * (expectation - 0.5) * 2 * 0.6)
    }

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
        case .semanticExpectation: return 0.5
        }
    }
}
