import NativeAgentShared
// Blueprint: | `QuietComposerEffort.swift` | Effort selection interface for a mounted composer |

public protocol QuietComposerEffort: Identifiable where ID == String {
    var label: String { get }
}
