import Foundation
import MacNerves
import SenseCore
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AgentScreen+Today.swift` | Home Today: the account since the previous verified message and the conversations that moved |

extension AgentScreen {
    static func todayReading(dataRoot: URL) throws -> (day: Date, conversations: [(activity: ConversationDay, title: String?)], asks: Presences.Reading) {
        let now = Date(), day = Calendar.current.startOfDay(for: now)
        guard try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) else { return (day: day, conversations: [], asks: .init()) }
        return (day, try conversations(dataRoot, from: day, through: now), Presences.includingChats(.init(), root: dataRoot, excluding: nil))
    }

    private static func conversations(_ dataRoot: URL, from: Date, through: Date) throws -> [(activity: ConversationDay, title: String?)] {
        let activity = try ChatHistoryIndex.shared(dataRoot: dataRoot).day(since: from, until: through)
        guard !activity.isEmpty else { return [] }
        let sessions = try ChatSessionIndexFile.snapshot(at: DataRootPaths.chatSessionIndex(in: dataRoot))
        return activity
            .filter { $0.session != Attention.stream && !sessions.sessionConversation.isHelper($0.session) }
            .sorted { ($0.last, $0.session) > ($1.last, $1.session) }
            .map { row in
                let title = sessions.byID[row.session]?["title"]?.stringValue
                    .flatMap { clip(ChatSecretRedactor.redactText($0), 60).trimmedNonEmpty }
                return (activity: row, title: title)
            }
    }

    static func todayLine(_ entry: (activity: ConversationDay, title: String?), world: AgentWorld, person: String)
        -> (title: String, detail: String) {
        let activity = entry.activity
        let peers = Set(activity.peers.map { peer in
            world.contacts.first { $0.id == peer || $0.agents.contains(peer) }?.name ?? world.identity.peerNames[peer] ?? "an agent"
        }).sorted().joined(separator: ", ")
        let who = activity.routes.contains("agent-bridge") ? (peers.isEmpty ? "an agent" : peers) : person
        return (entry.title ?? who, todayDetail(activity, agents: peers.isEmpty ? nil : peers))
    }

    static func todayDetail(_ activity: ConversationDay, agents: String?) -> String {
        var detail: [String] = []
        if activity.routes.contains("chat"), !activity.routes.contains("agent-bridge") { detail.append("Mac chat") }
        if activity.routes.contains("telegram") { detail.append("Telegram") }
        if activity.routes.contains("ios") { detail.append("iPhone") }
        if activity.routes.contains("slack") { detail.append("Slack") }
        if activity.routes.contains("agent-bridge") { detail.append("with " + (agents ?? "an agent")) }
        detail.append("\(activity.theirs) from them · \(activity.mine) mine")
        return detail.joined(separator: " · ")
    }

    static func todayRoom(workspace: WorkspaceOperation, dataRoot: URL, scope: String, now: Date = Date()) async -> String {
        let restricted = workspace.previewing || workspace.turn?.doorPreview != nil || WorkAudience(workspace, scope: scope, root: dataRoot).limited
        let visit = restricted ? nil : workspace.turn.flatMap(UserTurnStamp.visit)
        let day = Calendar.current.startOfDay(for: now)
        var account = TodayAccount(day: day, previous: visit?.previous, now: now)
        do {
            guard try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) else {
                return "TODAY · Remember across conversations is off."
            }
        } catch { return nameFailure(error) }
        if let visit, let turn = workspace.turn {
            await account.read(turn: turn, door: visit.door, store: workspace.jobs)
        }
        var lines = account.lines
        do {
            let rows = try conversations(dataRoot, from: account.start, through: now)
            if let first = rows.first {
                let world = await readWorld(workspace: workspace, dataRoot, now: now)
                let person = names(dataRoot).person
                lines.append("Conversations since " + account.time(account.start))
                for entry in rows {
                    let line = todayLine(entry, world: world, person: person)
                    lines.append([account.time(entry.activity.last), clip(line.title, 60), line.detail,
                                  String(entry.activity.session.prefix(8))].joined(separator: " · "))
                }
                lines.append("Open one: chat.search {session_id:\"\(first.activity.session.prefix(8))\",sort:\"newest\"}")
            } else { lines.append("No indexed conversations in this period.") }
        } catch { lines.append("Conversations unavailable: " + nameFailure(error)) }
        return lines.joined(separator: "\n")
    }
}
