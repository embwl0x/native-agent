import DeskCore
// Blueprint: | `QuietCognitionLane+Settings.swift` | Cognition-lane fields for Settings |

extension QuietCognitionLane {
    public func setEnabled(_ enabled: Bool, runtime: NativeCognitionRuntime) async {
        switch self {
        case .reply(let part): await runtime.setReplyInfluence(part, enabled: enabled)
        case .background: await runtime.setBackgroundEnabled(enabled)
        case .reflection: await runtime.setReflectionEnabled(enabled)
        case .organism: await runtime.setOrganismKernelEnabled(enabled)
        }
    }
}
