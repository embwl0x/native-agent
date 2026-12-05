import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopRunner.swift` | Loop runner execution and stop port |

public protocol LoopRunner: Sendable {
    var loopId: String { get }
    var wake: OrganWake { get }
    var waitingOn: String { get }
    /// True for a pass that works on the agent's persona, memory, mind or growth. Before setup finishes there is no agent, so the scheduler does not
    /// start it: its tick reads "not needed" and records no failure.
    var needsAgent: Bool { get }
    /// Return the worker's outcome on its own terminal event or cancellation; elapsed time decides nothing.
    func tickOutcome() async -> LoopTickOutcome
    /// Do not reimplement tick: its sole purpose is to discard the required tickOutcome result.
    func tick() async
    /// Stop must cancel and drain work intentionally retained beyond an admitted tick.
    func shutdown() async
}

public extension LoopRunner {
    var waitingOn: String { "\(loopId) tick to return; cancel by switching the loop off or quitting NativeAgent" }
    var needsAgent: Bool { false }

    func tick() async {
        _ = await tickOutcome()
    }

    func shutdown() async {}
}
