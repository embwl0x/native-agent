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
    /// From the sleep moment until the night settles, or something owed or the user arrives. The world waits unweighed.
    var asleep = false
    /// The runtime owns admission across suspensions, not just the actor's synchronous slices.
    var admitted = false
    var released = ScopedWaiter()
    /// An unfinished landing/record/claim stays this batch's work; a later admission finishes it before landing anything else.
    var batch: AttentionBatch?
    /// Unsettled returns keep their original payload; failed thoughts return zero drive.
    var returns: [AttentionReturn] = []
    var handoffs: [UUID: Task<Void, Never>] = [:]
    var weighing: Task<TurnWeigh.Weighed, Never>?
}

struct AttentionBatch {
    let at: Date
    let mode: String
    let stream: any AttentionStream
    var crossings: [AttentionCrossing]
}

struct AttentionCrossing {
    let node: AttentionNode
    let drive: Double
    let readings: JSONValue?
    let hour: (happening: String, opportunity: HourOpportunity)?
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
