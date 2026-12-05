import DeskCore
// Blueprint: | `DeskTaskStart.swift` | Started Desk item and its carrying job |

public struct DeskTaskStart: Sendable {
    public let deskItem: DeskItem
    public let job: String
}
