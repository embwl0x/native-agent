import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+SchedulerActions.swift` | Desk creation through the body act owner |

@MainActor
extension AppModel {
    @MainActor
    func createDeskTask(title: String, objective: String) async -> NewDeskTaskOutcome {
        do {
            _ = try await client.act(.createDeskTask(title: title, objective: objective)).checkedCommit()
            statusText = "Desk task created"
            return .created
        } catch {
            statusText = "Task creation was not confirmed. \(error.localizedDescription)"
            return .failed(.interrupted(error))
        }
    }

}
