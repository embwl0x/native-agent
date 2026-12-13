import NativeAgentShared
// Blueprint: | `QuietComposerModel.swift` | Model selection interface for a mounted composer |

public protocol QuietComposerModel: Identifiable where ID == String {
    var displayName: String { get }
}
