// Blueprint: | `RefusingJobRunner.swift` | Default job runner that refuses before an external process starts. |

public struct RefusingJobRunner: JobRunner {
    public init() {}
    public func serves(_ contact: AgentPeerContact) -> Bool { true }
    public func start(_ job: JobStart) async throws -> JobRun {
        throw JobRefusal("No job door for \(job.contact.name) yet. Nothing was sent; agent.message still reaches it.")
    }
}
