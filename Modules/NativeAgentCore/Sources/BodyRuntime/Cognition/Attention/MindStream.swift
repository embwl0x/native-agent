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
    var returning: [String: ReturnPass] = [:]
    var thinking = false
    var thoughtOffered = false
    var thoughts: [(attended: Attended, done: CheckedContinuation<Void, Never>?)] = []
    var nightBegan: Date?
    var nightAdmission: ScopedWaiter?
    var nightWork: (@Sendable (Attended) async -> Void)?
    var work: [UUID: Task<Void, Never>] = [:]
    var closed = false
    var seated = 0
    var waitingForSeat: [ScopedWaiter] = []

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
        await recoverNightSettlements()
        await recoverUnstartedThoughts()
        await attention.installStream(self)
    }

    public func close() async {
        closed = true
        while !work.isEmpty {
            let running = Array(work.values)
            for task in running { task.cancel() }
            for task in running { await task.value }
        }
    }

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
