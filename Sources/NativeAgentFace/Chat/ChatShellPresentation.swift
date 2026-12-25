import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `ChatShellPresentation.swift` | `ChatShellStatus`, `ChatShellCopy`; the conversation's own read and failure status and composer/greeting copy |


enum ChatShellStatus: Equatable, Sendable {
    enum ConversationRead: Equatable, Sendable {
        case missing
        case waiting(String)
        case unavailable
        case trouble
        case ready
    }

    case settled
    case conversationStatus(String, failed: Bool)
    case trouble

    static func make(conversation: ConversationRead) -> Self {
        switch conversation {
        case .ready: return .settled
        case .missing: return .conversationStatus("Reading conversation…", failed: false)
        case .waiting(let on): return .conversationStatus("Waiting on \(on)…", failed: false)
        case .unavailable: return .conversationStatus("Conversation unavailable", failed: true)
        case .trouble: return .trouble
        }
    }

    var text: String {
        switch self {
        case .settled: ""
        case .conversationStatus(let status, _): status
        case .trouble: "That turn didn't finish"
        }
    }

    var color: Color {
        switch self {
        case .settled: NativeAgentShell.calm
        case .conversationStatus(_, let failed): failed ? NativeAgentShell.trouble : NativeAgentShell.secondary
        case .trouble: NativeAgentShell.trouble
        }
    }
}

enum ChatShellCopy {
    static let composerPlaceholder = "Message me"
    static let unreadableTitle = "I couldn't read this conversation"
    static let unopenedTitle = "I couldn't open this conversation"

    static func greetingTitle(_ name: String) -> String { "Hi, I'm \(name)." }
    static let greetingDetail =
        "I live on this Mac. Ask me anything, or hand me something: tomorrow to plan, a reply to write, a file to explain."
    static let greetingChips = [
        "What can you do here?",
        "What's on my Mac right now?",
        "Tell me about yourself",
    ]

    static func workingRowTitle(agentName: String) -> String { agentName + " with agents" }
    static let conversationsTitle = "Chats"
    static let newConversationTitle = "New chat"
    static let briefsRowTitle = "Morning briefs"
}
