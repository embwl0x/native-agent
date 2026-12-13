// Blueprint: | `RefusingJobRunner.swift` | Default job runner that refuses before an external process starts. |

public struct RefusingJobRunner: JobRunner {
    public init() {}
    public func serves(_ contact: AgentPeerContact) -> Bool { true }
    public func start(_ job: JobStart) async throws -> AsyncThrowingStream<JobEvent, Error> { throw refusal(job.contact) }
    public func resume(_ job: JobStart, session: String) async throws -> AsyncThrowingStream<JobEvent, Error> { throw refusal(job.contact) }
    public func cancel(session: String) async throws {}
    private func refusal(_ contact: AgentPeerContact) -> JobRefusal {
        JobRefusal("No job door for \(contact.name) yet. Nothing was sent; agent.message still reaches it.")
    }
}
