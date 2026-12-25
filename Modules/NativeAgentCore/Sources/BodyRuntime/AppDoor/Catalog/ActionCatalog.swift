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
        var rows = BrowserActions.webActions.holding(.page)
        rows += FileActions.fileActions.holding(.file, writes: .own)
        rows += MemoryActions.memoryReadActions.holding(.own)
        rows += ChatActions.historyActions.holding(.own)
        rows += QuietAdminActions.personaActions.holding(.own)
        rows += ChatActions.turnActions.holding(.own)
        rows += PersonalAppActions.personalAppActions
        rows += ScheduleActions.schedulerActions.holding(.own)
        rows += MemoryActions.memoryWriteActions.holding(.own)
        rows += DeskActions.collaborationActions.holding(.own)
        rows += MemoryActions.innerStateActions.holding(.own)
        rows += DeskActions.deskActions.holding(.own)
        rows += StudioActions.studioActions.holding(.own)
        rows += MemoryActions.memoryReviewActions.holding(.own)
        rows += BotActions.standingBotActions(minimumInterval: minimumInterval).holding(.own)
        rows += AgentCommsActions.agentCommunicationActions.holding(.own)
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
