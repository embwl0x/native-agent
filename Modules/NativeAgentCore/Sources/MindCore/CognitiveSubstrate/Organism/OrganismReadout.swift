import Foundation
// Blueprint: | `OrganismReadout.swift` | Live body readout and its evidence |

public struct OrganismReadout: Sendable, Equatable {
    public var generatedAt: Date
    public var bodyLine: String?
    public var chemicalState: ChemicalState
    public var bodySchema: BodySchema
    public var diurnal: OrganismDiurnalRead?
    public var prospect: OrganismProspect?
    public var tenderNamed: Bool

    public init(
        generatedAt: Date,
        bodyLine: String? = nil,
        chemicalState: ChemicalState = .neutral,
        bodySchema: BodySchema = .neutral,
        diurnal: OrganismDiurnalRead? = nil,
        prospect: OrganismProspect? = nil,
        tenderNamed: Bool = false
    ) {
        self.generatedAt = generatedAt
        self.bodyLine = bodyLine
        self.chemicalState = chemicalState
        self.bodySchema = bodySchema
        self.diurnal = diurnal
        self.prospect = prospect
        self.tenderNamed = tenderNamed
    }

    /// A clock alone is not a feeling; unchanged chemistry remains neutral and silent.
    public var isNeutral: Bool {
        bodyLine == nil && chemicalState.isNeutral && bodySchema.compatibilityIsNeutral
    }
}
