import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `WorkRound+Stopped.swift` | What the user's Stop did to a piece of work, told by the owners of each part: what ended since, what is still ending and not confirmed, and what had already left, which a Stop never calls back |

extension WorkRound {
    static func whatStopped(_ item: DeskItem, dataRoot: URL) async -> [String] {
        let session = item.workSession, since = DeskClock.parseISO(item.round?.at ?? item.updatedAt) ?? .distantPast
        do {
            let jobs = try AgentJobStore(dataRoot: dataRoot).jobs().filter { WorkConversation.gave($0, in: session) }
            let commands = try await ExperienceStore.at(dataRoot).returned(on: session, since: since)
                .filter { $0.subject.hasPrefix(BodyCommands.subject) }.map(\.words)
            let over = jobs.filter { job in job.state.isTerminal && job.endedAt.map { $0 >= since } == true }
            let ended = over.filter { $0.state == .stopped }.map(\.name), finished = over.filter { $0.state != .stopped }.map(\.name)
            let round = ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).contains { $0.sessionId == session } ? ["the round I was in"] : []
            let ending = round + jobs.filter { !$0.state.isTerminal }.map(\.name) + (await BodyCommands.shared.running(in: session, dataRoot: dataRoot))
            let sends = try HeldSends(dataRoot: dataRoot).work().rows.filter { $0.awaited && $0.sent?.scope == session }.compactMap { $0.sent?.name }
            var messages = 0
            if let turn = try await last(session, dataRoot: dataRoot) {
                messages = MemoryManagerAct.sent(in: try await acts(turn, session: session, dataRoot: dataRoot))
            }
            var left = Set(sends).sorted().map { "a message to " + $0 }
            if messages > 0 { left.append((messages == 1 ? "one message" : "\(messages) messages") + " sent in its last round") }
            let lines = [line("Stopped: ", ended), line("Ended by itself first: ", finished), line("Still ending, not confirmed yet: ", ending),
                         line("Had already left: ", left, " A stop does not call it back.")]
            return lines.compactMap { $0 } + commands.prefix(3).map { $0 + "." }
        } catch {
            return ["What the Stop reached could not be read: " + error.localizedDescription]
        }
    }

    private static func line(_ lead: String, _ things: [String], _ end: String = "") -> String? {
        guard !things.isEmpty else { return nil }
        let more = things.count > 4 ? " and \(things.count - 4) more" : ""
        return lead + things.prefix(4).joined(separator: ", ") + more + "." + end
    }
}
