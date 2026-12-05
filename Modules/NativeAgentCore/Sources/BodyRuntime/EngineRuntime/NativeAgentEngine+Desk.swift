import DeskCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `NativeAgentEngine+Desk.swift` | Admit new user Desk tasks and start their carrying jobs |

extension NativeAgentEngine {
    public func submitDeskTask(title: String, objective: String, project: String = DeskItem.tasksProject) async throws -> DeskTaskStart {
        let root = dataRoot
        let store = SwiftNativeDeskStore(dataRoot: root)
        let item = try await store.createItem(kind: DeskItem.tasksKind, project: project, title: String(title.prefix(160)),
            summary: String(objective.prefix(600)))
        let receipt = await AgentJobs.commission(["agent": .string(AgentJob.own), "brief": .string(objective), "desk": .string(item.handle)],
            session: nil, surface: "desk", ceiling: .denied(reason: "a Desk task starts a line of the agent's own, never another agent"),
            limits: (peers: [], elevated: [], fileAccess: .init()), service: agentJobs, register: AppToolExecutor.jobRegistrar(dataRoot: root))
        guard receipt.objectValue?["status"] == .string("accepted"), let job = receipt.objectValue?["job"]?.stringValue else {
            let why = receipt.objectValue?["detail"]?.stringValue ?? "its line did not start"
            throw ToolFailureError("Desk item \(item.alias) was kept, but no line took it: \(why)", effects: .occurred,
                owner: "Desk item \(item.handle)", recovery: .reconcile)
        }
        return DeskTaskStart(deskItem: item, job: job)
    }
}
