import Synchronization
import NativeAgentCore
import ProviderRouting
// Blueprint: | `JobDoorOut.swift` | Job event publication, terminal output and permission failures. |

final class JobDoorOut: Sendable {
    private let continuation: AsyncThrowingStream<JobEvent, Error>.Continuation
    let organ: String
    private let ended = Atomic(false)
    private let process: AgentLineProcess?
    private let permissionFailure = Mutex<JobDoorFailure?>(nil)

    var permissionFailureMessage: String? { permissionFailure.withLock { $0?.message } }

    init(_ continuation: AsyncThrowingStream<JobEvent, Error>.Continuation, contact: AgentPeerContact,
         process: AgentLineProcess? = nil) {
        self.continuation = continuation
        self.process = process
        organ = "agent:" + contact.name.lowercased()
    }

    func send(_ event: JobEvent) {
        let ending: Bool = if case .ended = event { true } else { false }
        let wasEnded = ending ? ended.exchange(true, ordering: .acquiringAndReleasing) : ended.load(ordering: .acquiring)
        guard !wasEnded else { return }
        switch event {
        case .working(let note): OrganPulse.record(organ, .worked, note: String(note.prefix(200)))
        case .ended(.finished, _): OrganPulse.record(organ, .worked, note: "finished the job")
        case .ended(.failed(let why), _): OrganPulse.record(organ, .failed, note: String(why.prefix(300)))
        case .ended(.stopped(let why), _): OrganPulse.record(organ, .stopped, note: String(why.prefix(300)))
        case .started, .needsYou, .deliverable: break
        }
        continuation.yield(event)
        if ending { continuation.finish() }
    }

    func fail(_ failure: JobDoorFailure) {
        if let process {
            permissionFailure.withLock { if $0 == nil { $0 = failure } }
            process.failOutput(failure)
            return
        }
        guard !ended.exchange(true, ordering: .acquiringAndReleasing) else { return }
        OrganPulse.record(organ, .failed, note: String(failure.message.prefix(300)))
        continuation.finish(throwing: failure)
    }

    /// The agent's stop ends the stream before the run does, so its beat is recorded here and nothing more is sent.
    func stopped(_ why: String) {
        guard !ended.exchange(true, ordering: .acquiringAndReleasing) else { return }
        OrganPulse.record(organ, .stopped, note: why)
    }

}
