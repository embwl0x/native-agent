// Blueprint: | `MacVisualWindowRecord.swift` | Native window stacking, bounds and obstruction evidence |

struct MacVisualWindowRecord: Sendable, Equatable {
    let number: Int
    let ownerPID: Int32
    let ownerName: String
    let layer: Int
    let frame: MacAXFrame
    let alpha: Double
}
