import Foundation

// Blueprint: | `OrganismResolutionFelt.swift` | `OrganismResolutionFelt`: bounded notable resolutions with aboutness |


public struct OrganismResolutionFeltEvent: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case relief
        case disappointment
    }

    public let kind: Kind
    public let pathKind: OrganismPredictionKind
    public let sourceOrgan: String
    public let magnitude: Double
    public let occurredAt: Date
    public let semanticScope: OrganismSemanticScope?
    public let semanticCare: OrganismSemanticCare?

    public init(
        kind: Kind,
        pathKind: OrganismPredictionKind,
        sourceOrgan: String,
        magnitude: Double,
        occurredAt: Date,
        semanticScope: OrganismSemanticScope? = nil,
        semanticCare: OrganismSemanticCare? = nil
    ) {
        self.kind = kind
        self.pathKind = pathKind
        self.sourceOrgan = sourceOrgan
        self.magnitude = magnitude
        self.occurredAt = occurredAt
        self.semanticScope = pathKind == .semanticExpectation ? semanticScope : nil
        self.semanticCare = self.semanticScope == nil ? nil : semanticCare
    }
}

public enum OrganismResolutionFelt {
    static let reliefBracingFloor = 0.35
    static let disappointmentExpectationFloor = 0.6
    static let feltInterval: TimeInterval = 3600

    public static func events(
        before: OrganismPredictionLedger,
        after: OrganismPredictionLedger,
        at now: Date
    ) -> (events: [OrganismResolutionFeltEvent], stamped: OrganismPredictionLedger) {
        var stamped = after
        var out: [OrganismResolutionFeltEvent] = []
        for (id, resolved) in after.predictions {
            guard let prior = before.predictions[id], prior.status == .pending else { continue }
            guard OrganismProspectiveAffect.carriesFeeling(prior.kind) else { continue }
            guard prior.horizon == nil else { continue }
            switch resolved.status {
            case .satisfied:
                let bracing = min(
                    1,
                    OrganismProspectiveAffect.predictionBracingContribution(prior, ledger: before, at: now).bracing
                        + OrganismProspectiveAffect.violationShadow(before, at: now)
                )
                guard bracing >= reliefBracingFloor,
                      rateAllows(kind: prior.kind, in: stamped, at: now) else { continue }
                out.append(OrganismResolutionFeltEvent(
                    kind: .relief, pathKind: prior.kind,
                    sourceOrgan: prior.sourceOrgan,
                    magnitude: bracing, occurredAt: now,
                    semanticScope: prior.semanticScope, semanticCare: prior.semanticCare
                ))
                stamp(kind: prior.kind, in: &stamped, at: now)
            case .violated:
                let expectation = 0.5 * OrganismProspectiveAffect.pathConfidence(for: prior.kind, in: before.bodyConfidence)
                    + 0.5 * prior.confidence
                guard expectation >= disappointmentExpectationFloor,
                      rateAllows(kind: prior.kind, in: stamped, at: now) else { continue }
                out.append(OrganismResolutionFeltEvent(
                    kind: .disappointment, pathKind: prior.kind,
                    sourceOrgan: prior.sourceOrgan,
                    magnitude: expectation - 0.5, occurredAt: now,
                    semanticScope: prior.semanticScope, semanticCare: prior.semanticCare
                ))
                stamp(kind: prior.kind, in: &stamped, at: now)
            default:
                continue
            }
        }
        return (out.sorted { $0.sourceOrgan < $1.sourceOrgan }, stamped)
    }

    private static func rateAllows(
        kind: OrganismPredictionKind,
        in ledger: OrganismPredictionLedger,
        at now: Date
    ) -> Bool {
        guard let last = ledger.lastResolutionFeltAt?[kind.rawValue] else { return true }
        return now.timeIntervalSince(last) >= feltInterval
    }

    private static func stamp(
        kind: OrganismPredictionKind,
        in ledger: inout OrganismPredictionLedger,
        at now: Date
    ) {
        var stamps = ledger.lastResolutionFeltAt ?? [:]
        stamps[kind.rawValue] = now
        let valid = Set([
            OrganismPredictionKind.toolCompletion, .providerCompletion,
            .phoneDelivery, .approvalResolution, .workflowAdvance,
            .semanticExpectation,
        ].map(\.rawValue))
        ledger.lastResolutionFeltAt = stamps.filter { valid.contains($0.key) }
    }
}
