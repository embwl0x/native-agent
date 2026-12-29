import Foundation
import MindCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AttentionState.swift` | Retain attention batches, crossings and returns |

struct AttentionState {
    var stream: (any AttentionStream)?
    var opened = false
    var opening = false
    var openingHappenings: [String: Experience] = [:]
    var stateChangedAt = Date()
    var asleep = false
    var admitted = false
    var released = ScopedWaiter()
    var batch: AttentionBatch?
    var returns: [AttentionReturn] = []
    var handoffs: [UUID: Task<Void, Never>] = [:]
    var weighing: Task<TurnWeigh.Weighed, Never>?
    var hearings: [String: Task<HappeningHearing, Never>] = [:]
    var lastHearing: Task<HappeningHearing, Never>?
    var newsOwed = false
    var caresMoved = false
    var waitsForHello = false
    var waitsToThink: Set<String> = []

    func cancelAsking() {
        weighing?.cancel()
        for hearing in hearings.values { hearing.cancel() }
    }
}

struct AttentionBatch {
    let epoch: UInt64
    let at: Date
    let mode: String
    let stream: any AttentionStream
    var crossings: [AttentionCrossing]
}

struct AttentionCrossing {
    let node: AttentionNode
    let drive: Double
    let readings: JSONValue?
    let once = "attention.ignite:" + UUID().uuidString
    var claimed: Attended?
}

struct AttentionReturn {
    let attended: Attended
    let drive: Double
    let at: Date
    let once = "attention.restore:" + UUID().uuidString
    var restored = false
}
