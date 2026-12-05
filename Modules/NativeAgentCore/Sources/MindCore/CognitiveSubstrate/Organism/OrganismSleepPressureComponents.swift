import Foundation
// Blueprint: | `OrganismSleepPressureComponents.swift` | Circadian and homeostatic sleep pressure components |

public struct OrganismSleepPressureComponents: Sendable, Equatable {
    public var predictionResidual: Double
    public var transitionSurprise: Double
    public var contradictionResidual: Double
    public var fieldChargeResidual: Double
    public var calibrationResidual: Double

    public init(
        predictionResidual: Double = 0,
        transitionSurprise: Double = 0,
        contradictionResidual: Double = 0,
        fieldChargeResidual: Double = 0,
        calibrationResidual: Double = 0
    ) {
        self.predictionResidual = predictionResidual.finiteClamped01()
        self.transitionSurprise = transitionSurprise.finiteClamped01()
        self.contradictionResidual = contradictionResidual.finiteClamped01()
        self.fieldChargeResidual = fieldChargeResidual.finiteClamped01()
        self.calibrationResidual = calibrationResidual.finiteClamped01()
    }
}
