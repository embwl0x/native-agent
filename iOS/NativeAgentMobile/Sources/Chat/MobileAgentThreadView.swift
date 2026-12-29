import SwiftUI
import Foundation
import NativeAgentShared
// Blueprint: | `MobileAgentThreadView.swift` | A contact's conversation, each of our messages with what became of it under it, and the message form whose send and check speak of that message alone, over the signed Mac owner |

enum MobileAgentPresentation {
    static func line(_ agent: MobileAgentRow) -> String {
        let state = agent.stateLine ?? "State not reported"
        guard let at = agent.lastActivityAt, at.isFinite, at > 0 else { return state }
        return state + " · " + Date(timeIntervalSince1970: at).formatted(date: .abbreviated, time: .shortened)
    }
}

struct MobileAgentThreadView: View {
    let id: String
    private let sync = iCloudSyncEngine.shared
    @Environment(PairingStore.self) private var pairing
    @Environment(ChatStore.self) private var chatStore
    @State private var busy = false
    @State private var again = false
    @State private var error: String?
    private var thread: MobileAgentThread? { sync.agentThreads[id] }
    private var listedAgent: MobileAgentRow? { sync.helpersSnapshot?.agents.first { $0.id == id } }
    private var agent: MobileAgentRow? { listedAgent ?? thread.map { sync.agentNewest[id] ?? $0.agent } }

    private var sendRestriction: String? {
        agent?.sendRestriction
    }
    private var session: FacePageSession { sync.pageSessions.page("contact/" + id) }

    var body: some View {
        AlivePage(title: agent?.name ?? "Agent", line: agent.map(MobileAgentPresentation.line) ?? "Conversation with another agent.") {
            if !pairing.isPaired { AliveUnpairedReason() }
            let shown = lines
            let sent = Dictionary(shown.lazy.filter { $0.standing != nil }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            FaceView(face: face(shown), door: door, session: session, leaf: { AnyView(sentMessage(sent[$0.key])) })
            if busy { ProgressView("Waiting for Mac…").aliveRow() }
        }
        .task(id: id) { await refresh() }
        .refreshable { await refresh() }
        .onChange(of: listedAgent?.summary) {
            guard sync.isBehind(thread, listedAgent) else { return }
            Task { await refresh() }
        }
    }

    private func face(_ shown: [MobileAgentLine]) -> PartFace {
        var sections: [PartFace.Section] = []
        if let unread = agent?.unread {
            sections.append(.init(id: "unread", rows: [.init(id: "cause", title: "I can’t read this conversation", detail: unread, tone: .quiet)]))
        }
        sections += shown.map(section)
        if shown.isEmpty, agent?.unread == nil {
            sections.append(.init(id: "conversation", rows: [
                .init(id: "waiting", title: thread != nil ? "No exchanges yet."
                    : busy ? "Reading conversation from the Mac…" : "This conversation has not reached this \(PhoneDevice.name).")
            ]))
        }
        if thread?.truncated == true {
            sections.append(.init(id: "excerpt-note", rows: [
                .init(id: "excerpt", title: "Recent excerpts; the full conversation remains on the Mac.", tone: .quiet)
            ]))
        }
        if let error {
            sections.append(.init(id: "refresh", rows: [.init(id: "cause", title: "The conversation didn’t refresh", detail: error, tone: .quiet)]))
        }
        if let agent {
            sections.append(.init(id: "details", title: "Connection details", rows: [
                .init(id: "via", title: agent.via, detail: agent.status.isEmpty ? nil : agent.status),
                .init(id: "exchange", title: "Last exchange", detail: agent.lastExchange)
            ], folded: true))
        }
        sections.append(.init(id: "message", title: "Message", rows: [], block: .init(kind: "form", key: "contact-message",
            fields: [.init(id: "text", label: "Message", kind: "lines", value: .string(""), required: true)],
            submit: [.init(id: "send", label: "Send", call: .init("contact.send", ["contact": .string(id)]),
                           unavailable: sendRestriction ?? (!pairing.isPaired ? "Pair with your Mac before sending." :
                            agent == nil ? "The contact has not arrived from the Mac." : nil))])))
        return PartFace(sections: sections)
    }

    private var lines: [MobileAgentLine] {
        let known = thread?.lines ?? []
        guard let pending = sync.agentSent[id], !pending.isEmpty else { return known }
        var seen = Set(known.map(\.id))
        return known + pending.filter { seen.insert($0.id).inserted }
    }

    private func section(_ line: MobileAgentLine) -> PartFace.Section {
        guard line.standing != nil else {
            return .init(id: "exchange-" + line.id, title: line.speaker, footer: Self.time(line), rows: [],
                         block: .init(kind: "document", key: line.id, text: line.text, format: "plain", copy: true))
        }
        return .init(id: "exchange-" + line.id, title: line.speaker, rows: [],
                     block: .init(kind: "leaf", key: line.id, leaf: "sent", alt: line.text))
    }

    private static func time(_ line: MobileAgentLine) -> String? {
        guard line.at.isFinite, line.at > 0 else { return nil }
        return Date(timeIntervalSince1970: line.at).formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder private func sentMessage(_ line: MobileAgentLine?) -> some View {
        if let line, let standing = line.standing {
            MobileSentMessage(text: line.text, time: Self.time(line), standing: standing).id(line.id)
        }
    }

    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: { _ in }, cancellationLabel: "Cancel waiting", waitingOn: "your Mac") { submission in
            if submission.checking { return await check(submission) }
            guard submission.expectedCall.action == "contact.send", let text = submission.values?["text"]?.stringValue else {
                return .interrupted(WireFailure(code: "contact_message_missing", message: "The message form needs its text.",
                    cause: nil, effects: .none))
            }
            guard pairing.isPaired, let agent, agent.sendRestriction == nil else {
                return FaceActOutcome(failure: .init(code: "contact_unavailable", message: sendRestriction
                    ?? "Read the paired Mac's contact before sending.", cause: nil, effects: .none), effects: .none)
            }
            let unplaced = sync.agentUnplaced[id]
            let message = unplaced?.text == text ? unplaced?.id ?? submission.id.uuidString : submission.id.uuidString
            sync.agentUnplaced[id] = (message, text)
            do {
                return placed(try await sync.agentThreadAction(id: id, text: text, message: message,
                    sessionID: chatStore.selectedSessionID ?? chatStore.mainConversation))
            } catch {
                let outcome = FaceActOutcome.phoneFailure(error)
                if outcome.effects == .none { sync.agentUnplaced[id] = nil }
                return outcome
            }
        }
    }

    private func placed(_ answer: AgentThreadAnswer) -> FaceActOutcome {
        sync.agentUnplaced[id] = nil
        error = answer.refreshIssue
        var committed: [FaceCommittedField] = [.init(id: "text", value: .string(""))]
        if let facts = answer.facts { committed.append(.init(id: "message_facts", value: facts)) }
        return FaceActOutcome(words: answer.standing?.word ?? "Message accepted by the Mac.", effects: .known, accepted: true, committed: committed)
    }

    private func check(_ submission: FaceActSubmission) async -> FaceActOutcome {
        let message = sync.agentUnplaced[id]?.id ?? submission.id.uuidString
        let answer: AgentThreadAnswer
        do { answer = try await sync.agentThreadAction(id: id, message: message) } catch { return .phoneFailure(error) }
        if answer.accepted { return placed(answer) }
        error = answer.refreshIssue
        func kept(_ words: String) -> FaceActOutcome { FaceActOutcome(words: words, effects: .known, accepted: true, committed: []) }
        if answer.standing != nil {
            sync.agentUnplaced[id] = nil
            return kept((answer.message ?? "I can’t tell whether this was sent.") + " Your words are still here.")
        }
        return switch answer.known {
        case .no: kept("This hasn’t reached your Mac. Your words are still here, and sending them again can’t send them twice.")
        case .yes, .unsure:
            kept("I can’t tell whether this reached your Mac. Your words are still here, and sending them again can’t send them twice.")
        case nil: FaceActOutcome(words: "The conversation was refreshed. Not sure your Mac received the original message.", effects: .unknown)
        }
    }

    private func refresh() async {
        guard !busy else { again = true; return }
        guard pairing.isPaired else { return }
        busy = true; error = nil
        defer { busy = false }
        repeat {
            again = false
            do { _ = try await sync.agentThreadAction(id: id) } catch { self.error = error.localizedDescription }
        } while error == nil && again && sync.isBehind(thread, listedAgent)
    }
}
