// Blueprint: | `TurnLifecycleFirstOutputGate.swift` | Claim first output once |

actor TurnLifecycleFirstOutputGate {
    private var claimed = false

    func claim() -> Bool {
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
