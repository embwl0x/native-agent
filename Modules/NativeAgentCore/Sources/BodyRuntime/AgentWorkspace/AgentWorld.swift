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
    var handed: Set<String> = []
    var chats: [AgentScreen.BridgeChat] = []
    var contacts: [AgentScreen.Contact] = []
    var routes: [AgentScreen.Contact] = []
    var threads: [String: AgentScreen.BridgeChat] = [:]
    var today: (day: Date, conversations: [(activity: ConversationDay, title: String?)], asks: Presences.Reading)?
    var senses: [String] = []
    var senseSources: [Int: [String]] = [:]
    var abilityRuns: [String: JSONValue] = [:]
    var senseFailures: [String] = []
    var identity = AgentContactIdentity(peers: [])
    var answered: [String: Date] = [:]
    var health: [String: AgentLocalHealth] = [:]
    var desk: DeskState?
    var deskPlan: DeskSequencing.Plan?
    var deskBoardCountSummary: String?
    var split = AgentScreen.DeskSplit()
    var bots: [BotDefinition] = []
    var latest: [UUID: ShelfEntry] = [:]
    var standings: [UUID: HelperStanding] = [:]
    var running: Set<UUID> = []
    var waiting = WaitingFace()
    var trials: [TrialLevers.Line] = []
    var reviews: (count: Int, capped: Bool) = (0, false)
    var phonePlaces: [PhonePlaceEvent] = []
    var thoughts: [MindLine] = []
    var owedToMe: [Experience] = []
    var found: [String: AgentDiscoveryOffer] = [:]
    var unread: [String] = []
    var pending: [String] = []
    var failures: [String: String] = [:]
    var readings: [String: (identity: UUID, at: Date)] = [:]
    var oldest: Date?
    var profile: PersonalityProfile?
    var work: [AgentScreen.JobGlance] = []
    var exchanges: HeldSends.Work?
    var lastVisit: Date?
    var includeDesk = true
    var linkDesk = true
    var presences: Presences.Reading?
    var worklog: JSONValue?

    mutating func take(_ circulation: DeskCirculation, now: Date) {
        let plan = circulation.sequencingPlan(at: now)
        desk = circulation.state
        deskPlan = plan
        deskBoardCountSummary = circulation.boardCountSummary
        let live = Set(work.filter(\.working).compactMap(\.desk))
        split = AgentScreen.deskSplit(circulation.state, boardItems: circulation.boardItems, plan: plan,
                                      waiting: waiting.refs(.desk), live: live, now: now)
    }
    var faults = Faults.Reading()
    var queueEvidence: (revision: String, context: MyQueue.Context, conditions: [String: Experience], times: [String: OneClock.Time])?
    var windows: [MacRoomWindow] = []

    struct MindLine: Sendable {
        let thought: Experience
        let attended: [Experience]
        let consequences: [Consequence]
        let exchange: String?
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
