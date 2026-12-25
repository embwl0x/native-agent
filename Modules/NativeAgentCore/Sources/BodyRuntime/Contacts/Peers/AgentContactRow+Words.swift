import Foundation
import NativeAgentCore
// Blueprint: | `AgentContactRow+Words.swift` | An agent said plainly: what it is, whether we can reach each other and what to press when we can't, and the opened row's route, proof and times |

extension AgentContactRow {
    public var about: String? {
        let recipes = AgentRecipeStore.snapshot()
        let hostID = contact.flatMap { AgentPeerStore.hostRowID($0.endpoint, recipes: recipes) } ?? id
        return recipes.hostsByID[hostID].map { TodayWords.firstSentence($0.description) }
    }

    var reconnects: Bool { contact.flatMap { AgentPeerStore.hostRowID($0.endpoint) } != nil }

    var address: URL? { candidate?.endpoint ?? candidate?.cardURL }

    public var reach: String {
        guard let contact else {
            return candidate?.setupFailure ?? about ?? candidate.flatMap { address == nil ? nil : TodayWords.firstSentence($0.detail) }
                ?? "On this Mac, and not connected to me."
        }
        if let failure = credentialFailure { return failure.localizedDescription }
        if let failure = candidate?.setupFailure { return failure }
        let oneWay = "It can message me. I can't start a conversation with it."
        if let health, let problem = health.problem {
            return health.replyStatus == "unverified" ? "Something changed on its side since we last talked. A test message shows whether it still answers."
                : TodayWords.firstSentence(problem)
        }
        if !credentialAvailable { return AgentPeerCredentials.unavailableDetail }
        if let health {
            switch health.status {
            case "waiting": return health.presenceStatus == nil ? TodayWords.firstSentence(health.detail) : "It gets my messages the next time it checks in."
            case "inbound_only": return oneWay
            case "live": return "It's here now."
            default: break
            }
        }
        if contact.unavailableAt != nil { return "I couldn't reach it when I last tried. \(reconnects ? "Reconnect" : "Send a test message") tries again." }
        let recipes = AgentRecipeStore.snapshot()
        if repliesOnly(recipes: recipes) { return oneWay }
        if contact.transport == .grokBot {
            return contact.grokSetup == "disconnected" ? "Disconnected. Its routine still needs cleaning up."
                : contact.grokSetup != "set up" ? "Its setup isn't finished."
                : contact.provenInboundAt == nil ? "It's set up. I haven't had an answer yet." : "We can message each other."
        }
        if contact.transport == .acp, !contact.canStartTurn {
            return "I can't start it until you approve its program. " + (reconnects ? "Reconnect asks you." : "Ask me in chat to connect it again.")
        }
        if contact.isReady { return "We can message each other." }
        if contact.transport == .mcpHost, let host = AgentPeerStore.hostRowID(contact.endpoint, recipes: recipes),
           recipes.hostsByID[host]?.reachedLive != true { return oneWay }
        if contact.provenInboundAt != nil { return "It can message me. I haven't had an answer to one of mine." }
        if contact.state == .sendOnly { return "I can message it. Its answers don't reach me." }
        return contact.provenOutboundAt == nil ? "It's set up. We haven't talked yet." : "I wrote to it. It hasn't answered."
    }

    func connection(historyFailure: String?) -> String {
        var lines = [displayName, route, status]
        if let contact {
            lines.append("Trusted switch: " + (contact.elevationAllowed ? "on" : "off"))
            if let at = contact.provenInboundAt { lines.append("Received a message · " + at) }
            if let at = contact.provenOutboundAt { lines.append("Sent a message · " + at) }
        }
        if let historyFailure { lines.append(historyFailure) }
        else if let lastExchange { lines.append("Last exchange · " + lastExchange) }
        return lines.joined(separator: "\n")
    }
}
