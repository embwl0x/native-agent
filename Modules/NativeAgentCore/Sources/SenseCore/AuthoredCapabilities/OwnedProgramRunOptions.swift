import PersistenceCore
// Blueprint: | `OwnedProgramRunOptions.swift` | Options controlling authored program run behavior |

public struct OwnedProgramRunOptions: Sendable {
    public var handsBack: Bool
    public init(handsBack: Bool = false) { self.handsBack = handsBack }
}
