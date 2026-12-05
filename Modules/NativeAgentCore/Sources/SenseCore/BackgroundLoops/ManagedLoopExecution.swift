import Foundation
// Blueprint: | `ManagedLoopExecution.swift` | Held managed loop execution and accounting |

struct ManagedLoopExecution: Sendable {
    let accounting = LoopTickAccounting()
}
