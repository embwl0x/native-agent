import Foundation
import MacNerves
import SenseCore
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AgentScreen+Today.swift` | Read and render today's conversations: doors, lines each way and a read for each |

extension AgentScreen {
    static func todayReading(dataRoot: URL) throws -> (day: Date, conversations: [(activity: ConversationDay, title: String?)]) {
        let now = Date()
        let day = Calendar.current.startOfDay(for: now)
        guard try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) else { return (day: day, conversations: []) }
        let activity = try ChatHistoryIndex.shared(dataRoot: dataRoot).day(since: day, until: now)
        guard !activity.isEmpty else { return (day: day, conversations: []) }
        let sessions = try ChatSessionIndexFile.snapshot(at: DataRootPaths.chatSessionIndex(in: dataRoot))
        let conversations = activity
            .filter { $0.session != Attention.stream && !sessions.sessionConversation.isHelper($0.session) }
            .sorted { ($0.last, $0.session) > ($1.last, $1.session) }
            .map { row in
                let title = sessions.byID[row.session]?["title"]?.stringValue
                    .flatMap { clip(ChatSecretRedactor.redactText($0), 60).trimmedNonEmpty }
                return (activity: row, title: title)
            }
        return (day: day, conversations: conversations)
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

    static func todayRoom(workspace: WorkspaceOperation, dataRoot: URL, now: Date = Date()) async -> String {
        var world = await readWorld(workspace: workspace, dataRoot, now: now)
        do { world.today = try todayReading(dataRoot: dataRoot) } catch { return nameFailure(error) }
        guard let rows = world.today?.conversations, !rows.isEmpty else {
            return screen(["TODAY"], [["No conversations have moved today, or Remember across conversations is off."]], verbs: [])
        }
        let person = names(dataRoot).person
        var lines = rows.prefix(30).map { entry -> String in
            let line = todayLine(entry, world: world, person: person)
            let when = friendly(entry.activity.last, now: now), id = String(entry.activity.session.prefix(8))
            return [clip(line.title, 60), line.detail, when, id].joined(separator: " · ")
        }
        if rows.count > 30 { lines.append("+\(rows.count - 30) earlier today") }
        lines.append("One conversation's newest lines: app {action:\"chat.search\", args:{session_id:\"\(rows[0].activity.session.prefix(8))\", "
            + "sort:\"newest\", limit:12}}")
        return screen(["TODAY", "newest first"], [[daySoFar(world, pointer: false) ?? ""], lines], verbs: [])
    }
}
