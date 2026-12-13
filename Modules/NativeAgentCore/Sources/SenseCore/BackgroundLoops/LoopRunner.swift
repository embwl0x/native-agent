import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopRunner.swift` | Loop runner execution and stop port |

public protocol LoopRunner: Sendable {
    var loopId: String { get }
    var wake: OrganWake { get }
    var waitingOn: String { get }
    var needsAgent: Bool { get }
    func tickOutcome() async -> LoopTickOutcome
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
