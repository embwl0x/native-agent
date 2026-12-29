import Synchronization
import NativeAgentCore
import ProviderRouting
// Blueprint: | `JobDoorOut.swift` | One owner of a job's open requests and its published events: a question, its answer and the one ending go out in the order they became true |

final class JobDoorOut: Sendable {
    private struct Said {
        var ended = false
        var accepted = false
        var asking: [JobPermissionRequest] = []
    }

    private let continuation: AsyncThrowingStream<JobEvent, Error>.Continuation
    private let organ: String
    private let said = Mutex(Said())

    init(_ continuation: AsyncThrowingStream<JobEvent, Error>.Continuation, contact: AgentPeerContact) {
        self.continuation = continuation
        organ = "agent:" + contact.name.lowercased()
    }

    func send(_ event: JobEvent) {
        said.withLock { publish(event, &$0) }
    }

    func ask(_ request: JobPermissionRequest) {
        said.withLock {
            $0.asking.append(request)
            publish(.needsYou(request), &$0)
        }
    }

    func answered(_ id: String) {
        said.withLock { said in
            said.asking.removeAll { $0.id == id }
            publish(said.asking.first.map(JobEvent.needsYou) ?? .answered(id), &said)
        }
    }

    private func publish(_ event: JobEvent, _ said: inout Said) {
        guard !said.ended else { return }
        switch event {
        case .accepted:
            guard !said.accepted else { return }
            said.accepted = true
        case .working(let note, _): OrganPulse.record(organ, .worked, note: String(note.prefix(200)))
        case .ended(let outcome, _):
            said.ended = true
            switch outcome {
            case .finished: OrganPulse.record(organ, .worked, note: "finished the job")
            case .stopped(let why), .interrupted(let why): OrganPulse.record(organ, .stopped, note: String(why.prefix(300)))
            case .unknown: OrganPulse.record(organ, .worked, note: "No confirmed result yet")
            case .failed(let why), .notSent(let why): OrganPulse.record(organ, .failed, note: String(why.prefix(300)))
            }
        case .needsYou, .suspended, .answered, .deliverable, .stopUnconfirmed: break
        }
        continuation.yield(event)
        if said.ended { continuation.finish() }
    }
}
