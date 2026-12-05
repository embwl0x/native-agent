// Blueprint: | `QuietCognitionLane+Settings.swift` | Cognition-lane fields for Settings |

extension QuietCognitionLane {
    public func setEnabled(_ enabled: Bool, runtime: NativeCognitionRuntime) async {
        switch self {
        case .capsule: await runtime.setCapsuleEnabled(enabled)
        case .background: await runtime.setBackgroundEnabled(enabled)
        case .reflection: await runtime.setReflectionEnabled(enabled)
        case .organism: await runtime.setOrganismKernelEnabled(enabled)
        }
    }
}
