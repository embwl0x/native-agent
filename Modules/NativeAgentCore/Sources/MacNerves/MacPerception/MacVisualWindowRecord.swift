// Blueprint: | `MacVisualWindowRecord.swift` | Native window stacking, bounds and obstruction evidence, whether macOS shows the window now and whether its app lets it be pictured |

struct MacVisualWindowRecord: Sendable, Equatable {
    let number: Int
    let ownerPID: Int32
    let ownerName: String
    let layer: Int
    let frame: MacAXFrame
    let alpha: Double
    let onScreen: Bool
    let shared: Bool
}
