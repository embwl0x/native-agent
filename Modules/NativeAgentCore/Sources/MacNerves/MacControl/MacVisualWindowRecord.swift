// Blueprint: | `MacVisualWindowRecord.swift` | Native window stacking, bounds and obstruction evidence |

/// Sight and watch hands share one stacking read; exclude agent overlays because input passes through them.
struct MacVisualWindowRecord: Sendable, Equatable {
    let number: Int
    let ownerPID: Int32
    let ownerName: String
    let layer: Int
    let frame: MacAXFrame
    let alpha: Double
}
