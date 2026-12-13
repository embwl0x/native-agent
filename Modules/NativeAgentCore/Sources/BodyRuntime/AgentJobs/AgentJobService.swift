import Foundation
// Blueprint: | `AgentJobService.swift` | Job store and transport runner selection. |

public struct AgentJobService: Sendable {
    public let store: AgentJobStore
    let dataRoot: URL
    let ownLine: OwnLineDoor
    private let runners: [any JobRunner]

    init(dataRoot: URL, store: AgentJobStore, own: OwnLineDoor, acpLaunch: @escaping @Sendable (String, [String], String, [String]) async throws -> [String]) {
        self.dataRoot = dataRoot
        self.store = store
        self.ownLine = own
        self.runners = [CodexJobDoor(dataRoot: dataRoot), ClaudeCodeJobDoor(dataRoot: dataRoot), ACPJobDoor(dataRoot: dataRoot, launch: acpLaunch)]
    }

    func runner(for contact: AgentPeerContact) -> any JobRunner {
        if let runner = runners.first(where: { $0.serves(contact) }) { return runner }
        let a2a = A2AJobDoor()
        if a2a.serves(contact) { return a2a }
        return RefusingJobRunner()
    }
}
