import MindCore
// Blueprint: | `CognitiveAffectState+Validation.swift` | Validate checked affect values for observatory reads |

extension CognitiveAffectState {
    public var observatoryValuesAreValid: Bool {
        (-1...1).contains(socialWarmth) && [arousal, uncertainty, taskPressure].allSatisfy {
            $0.isFinite && (0...1).contains($0)
        }
    }
}
