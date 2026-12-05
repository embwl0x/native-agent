import Foundation
import MacNerves
import SenseCore
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AgentWorld.swift` | Hold retained world evidence, freshness and source failures |

struct AgentWorld: Sendable {
    var records: [AgentConversationRecord] = []
    /// Keep handed-off helper entry IDs so delivered results do not announce twice.
    var handed: Set<String> = []
    var chats: [AgentScreen.BridgeChat] = []
    var contacts: [AgentScreen.Contact] = []
    var routes: [AgentScreen.Contact] = []
    var threads: [String: AgentScreen.BridgeChat] = [:]
    var jobs: [DelegationReadout] = []
    var today: (day: Date, conversations: [(activity: ConversationDay, title: String?)])?
    var senses: [String] = []
    var abilityRuns: [String: JSONValue] = [:]
    var senseFailures: [String] = []
    var identity = AgentContactIdentity(peers: [])
    var answered: [String: Date] = [:]
    var health: [String: AgentLocalHealth] = [:]
    var desk: DeskState?
    var deskPlan: DeskSequencing.Plan?
    var deskBoardCountSummary: String?
    var deskFailure: String?
    var split = AgentScreen.DeskSplit()
    var bots: [BotDefinition] = []
    var latest: [UUID: ShelfEntry] = [:]
    var running: Set<UUID> = []
    var approvals: [ApprovalRecord] = []
    var trials: [TrialLevers.Line] = []
    var reviews: (count: Int, capped: Bool) = (0, false)
    /// Count an approval's inbox card only once under OwnerAttentionPolicy.
    var asks = 0
    var newestAsk: String?
    var phonePlaces: [PhonePlaceEvent] = []
    var thoughts: [MindLine] = []
    var owedToMe: [Experience] = []
    var found: [String: AgentDiscoveryOffer] = [:]
    var unread: [String] = []
    var pending: [String] = []
    var failures: [String: String] = [:]
    /// Identity of each retained source result, including a failure. Home reuses only derivations of these exact owner readings.
    var readings: [String: (identity: UUID, at: Date)] = [:]
    var oldest: Date?
    var profile: PersonalityProfile?
    var work: [AgentScreen.JobGlance] = []
    var repairs: [Experience] = []
    var queueEvidence: (revision: String, context: MyQueue.Context, conditions: [String: Experience])?
    var asksToOpen: [InboxItemRecord] = []
    var windows: [MacRoomWindow] = []
    var mailPreviewAllowed: Bool?

    struct MindLine: Sendable {
        let thought: Experience
        let attended: [Experience]
    }

    var dayDoors: [String] {
        let rows = today?.conversations ?? []
        func moved(_ route: String) -> Int {
            rows.count { $0.activity.routes.contains(route) && (route == "agent-bridge" || !$0.activity.routes.contains("agent-bridge")) }
        }
        return [("chat", "in Mac chat"), ("telegram", "on Telegram"), ("ios", "on iPhone"), ("slack", "on Slack"), ("agent-bridge", "with agents")]
            .compactMap { route, words in
                let count = moved(route)
                return count > 0 ? "\(count) \(words)" : nil
            }
    }

    func sourceFailure(_ keys: String...) -> String? {
        let lines = keys.compactMap { failures[$0] }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    func healthID(for contact: AgentScreen.Contact, record: AgentConversationRecord?) -> String {
        let id = record?.agent ?? contact.id
        return health[id] == nil ? contact.id : id
    }
}
