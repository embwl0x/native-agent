// Blueprint: | `ToolCallReplayLedger.swift` | Bounded provider replay ledger keyed by tool call ID |

actor ToolCallReplayLedger<Payload: Sendable> {
    private var byToolUseID: [String: Payload] = [:]
    private var order: [String] = []
    private let limit = 512

    func record(_ payload: Payload, callIDs: [String]) {
        for id in callIDs where !id.isEmpty {
            if byToolUseID[id] == nil { order.append(id) }
            byToolUseID[id] = payload
        }
        while order.count > limit {
            byToolUseID.removeValue(forKey: order.removeFirst())
        }
    }

    func payload(forAny toolUseIDs: [String]) -> Payload? {
        for id in toolUseIDs {
            if let blocks = byToolUseID[id] { return blocks }
        }
        return nil
    }

    func forget(callIDs: [String]) {
        for id in callIDs { byToolUseID.removeValue(forKey: id) }
        order.removeAll { byToolUseID[$0] == nil }
    }
}
