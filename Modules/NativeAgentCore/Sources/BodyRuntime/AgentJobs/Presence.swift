import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `Presence.swift` | `Presence`: one session of another agent as it stands: whose it is, its title and folder, its standing since when, when its last turn stopped and what came of it, what it asks, how its last turn ended, and whether the agent said so itself or its own record did |

struct Presence: Sendable, Equatable {
    enum Known: Sendable, Equatable {
        case chat
        case told
        case summary
        case recorded(JobDoors.SessionContact)
    }

    enum Stop: String, Sendable {
        case finished
        case stopped
        case failed = "hit an error"
        case spent = "ran out of usage"
        case asks = "needs you"
    }

    let peer: String
    let name: String
    let session: String
    var title: String?
    var folder: String?
    var standing: SessionStory.Standing
    var since: Date?
    var stopped: Date?
    var question: String?
    var closingQuestion = false
    var closing: String?
    var ended: SessionStory.Ending?
    var why: String?
    let known: Known
    var process: ContactCaller?
    var request: String?
    var asked: String?
    var progress: String?
    var moved: Date?
    var exchange = Exchange()
    var launcher: String?
    var socket: String?

    var agent: String { known == .chat ? AgentJob.own : "peer:" + peer }
    var isOpen: Bool { standing != .closed }

    var stop: Stop? {
        switch standing {
        case .failed: .failed
        case .resting: .spent
        case .waiting: .asks
        case .idle, .closed:
            switch ended {
            case .answered: .finished
            case .stopped: .stopped
            case .failed: .failed
            default: nil
            }
        case .working, .unknown: nil
        }
    }

    var doing: String? { (exchange.by == nil ? asked ?? request : request ?? asked).map { "on \"" + AgentScreen.clip($0, 120) + "\"" } ?? closing.map { AgentScreen.clip($0, 120) } }

    var read: String {
        switch known {
        case .chat where launcher != nil: "helper sessions"
        case .chat: "chat.message {session_id:\"\(session)\",message_id:\"\(exchange.reply ?? exchange.id ?? "")\"}"
        case .summary: "saved summary " + session
        case .told: "agent.read {agent:\"\(agent)\"}"
        case .recorded(.codex): "codex.read {agent:\"\(agent)\", thread:\"\(session)\"}"
        case .recorded(.claude): "claude.read {session:\"\(session)\"}"
        }
    }

    var state: String { standing == .unknown && known == .told ? "connected" : standing.rawValue }

    static func kept(_ words: String?, _ bytes: Int = 1_200) -> String? {
        words?.trimmedNonEmpty.map { SessionStory.clip(Told($0), bytes).text }
    }

    func words(open: Bool, now: Date) -> String {
        var words: [String] = []
        if open, let title { words.append("\"" + AgentScreen.clip(title, 60) + "\"") }
        words.append(state)
        if let since { words.append(AgentScreen.age(max(0, now.timeIntervalSince(since)))) }
        var line = words.joined(separator: " ")
        if standing == .closed, let ended { line += ", last turn: " + ended.rawValue }
        guard open else { return line }
        if standing == .failed, let why { line += " (" + AgentScreen.clip(why, 60) + ")" }
        if let question { return line + ", asks: " + AgentScreen.clip(question, 160) }
        if standing != .working, let closing { line += ", last said: " + AgentScreen.clip(closing, 120) }
        return line
    }

    private var rank: Int {
        switch standing {
        case .waiting: 0
        case .failed: 1
        case .working: 2
        case .resting: 3
        case .idle: 4
        case .unknown: 5
        case .closed: 6
        }
    }

    static func foremostFirst(_ presences: [Presence]) -> [Presence] {
        presences.sorted {
            $0.rank == $1.rank ? ($0.since ?? .distantPast) > ($1.since ?? .distantPast) : $0.rank < $1.rank
        }
    }

    static func line(_ presences: [Presence], open: Bool, now: Date) -> String? {
        guard !presences.isEmpty else { return nil }
        let ordered = foremostFirst(presences)
        let more = ordered.count - 4
        return ordered.prefix(4).map { $0.words(open: open, now: now) }.joined(separator: "; ") + (more > 0 ? "; +\(more) more" : "")
    }
}
