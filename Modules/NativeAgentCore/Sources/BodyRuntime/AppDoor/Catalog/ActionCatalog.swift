import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ActionCatalog.swift` | Checked executor names, descriptors and schemas |

struct ActionCatalog: Sendable {
    static let catalog = Self(minimumInterval: BotRunLimits.minimumInterval)
    let ordered: [ActionDescriptor]
    let tools: [String: ActionDescriptor]
    let minimumInterval: TimeInterval?

    init(minimumInterval: TimeInterval?) {
        self.minimumInterval = minimumInterval
        var rows = BrowserActions.webActions
        rows += FileActions.fileActions
        rows += MemoryActions.memoryReadActions
        rows += ChatActions.historyActions
        rows += QuietAdminActions.personaActions
        rows += ChatActions.turnActions
        rows += PersonalAppActions.personalAppActions
        rows += ScheduleActions.schedulerActions
        rows += MemoryActions.memoryWriteActions
        rows += DeskActions.collaborationActions
        rows += MemoryActions.innerStateActions
        rows += DeskActions.deskActions
        rows += StudioActions.studioActions
        rows += MemoryActions.memoryReviewActions
        rows += BotActions.standingBotActions(minimumInterval: minimumInterval)
        rows += AgentCommsActions.agentCommunicationActions
        rows += MacActions.macActions
        ordered = rows
        tools = Dictionary(uniqueKeysWithValues: rows.map { ($0.schema.name, $0) })
    }

    func contract(_ tool: String) throws -> DoorArgsContract {
        guard let action = tools[tool] else {
            throw ToolFailureError("The action's input contract is unavailable.", effects: .none,
                owner: "Tool catalog", instruction: "Repair its registered schema before calling it again.")
        }
        return action.args
    }

    private static let latest = Mutex(catalog)

    static var current: Self {
        latest.withLock { snapshot in
            let interval = BotRunLimits.minimumInterval
            if snapshot.minimumInterval != interval { snapshot = Self(minimumInterval: interval) }
            return snapshot
        }
    }
}
