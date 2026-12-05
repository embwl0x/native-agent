import Foundation
import MindCore
import NativeAgentCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MindStream.swift` | Attention-stream admission, held work, lifecycle and close settlement. |

public actor MindStream: AttentionStream {
    let dataRoot: URL
    let engine: NativeAgentEngine.Reference
    let completionSender: any AgentBridgeCompletionSending
    var cognition: NativeCognitionRuntime?
    /// Happenings handed to a thought that has not settled: each is carried once.
    var carried: Set<String> = []
    /// Offers invalidate a route; the record owns their payloads.
    var returning: [String: Bool] = [:]
    var thinking = false
    var thoughtOffered = false
    var thoughts: [(attended: Attended, done: CheckedContinuation<Void, Never>?)] = []
    var nightBegan: Date?
    var nightAdmission: ScopedWaiter?
    var nightWork: (@Sendable (Attended) async -> Void)?
    /// The stream's running work (thoughts, returns, the night with its dream), held so closing the mind can stop and join it.
    var work: [UUID: Task<Void, Never>] = [:]
    var closed = false

    init(dataRoot: URL, engine: NativeAgentEngine.Reference, completionSender: any AgentBridgeCompletionSending) {
        self.dataRoot = dataRoot
        self.engine = engine
        self.completionSender = completionSender
    }

    var lifecycle: ReplyCompletionLedger {
        ReplyCompletionLedger.contactReplies(dataRoot: dataRoot)
    }

    public func open(attention: NativeCognitionRuntime, night: @escaping @Sendable (Attended) async -> Void) async {
        cognition = attention
        nightWork = night
        await attention.installStream(self)
    }

    /// The mind is closing: no thought, return or night starts from here, and every running one is stopped (its own settlement still runs) and
    /// joined before this returns.
    public func close() async {
        closed = true
        while !work.isEmpty {
            let running = Array(work.values)
            for task in running { task.cancel() }
            for task in running { await task.value }
        }
    }

    /// Runs one piece of the stream's work as a task the stream holds; the caller's cancellation reaches it, and so does closing. The task retires
    /// itself as its last step (as the night does), so a joined task is never still held: `close` sees each one leave and never spins on the actor.
    func held(_ body: @escaping @Sendable () async -> Void) async {
        let id = UUID()
        let task = Task {
            await body()
            await self.retire(id)
        }
        work[id] = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func retire(_ id: UUID) { work[id] = nil }

    /// Failure spends the drained drive but returns its payload; other returns keep both drive and payload.
    func giveBack(_ attended: Attended, failed: Bool = false) async {
        guard attended.node != nil, let drive = attended.drive else { return }
        let id = UUID()
        let task = Task { [cognition] in
            await settle { await cognition?.restoreDrive(attended, returning: failed ? 0 : drive) }
            self.retire(id)
        }
        work[id] = task
        await task.value
    }

}
