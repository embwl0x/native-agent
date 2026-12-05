import NativeAgentCore
// Blueprint: | `QuietSettingWrite.swift` | Settings write effect and detail |

public struct QuietSettingWrite: Sendable {
    public let turn: Turn
    public let detail: QuietWriteDetail

    public init(turn: Turn, detail: QuietWriteDetail) {
        self.turn = turn
        self.detail = detail
    }
}
