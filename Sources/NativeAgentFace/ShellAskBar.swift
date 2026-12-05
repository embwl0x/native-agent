import AppKit
import SwiftUI
import NativeAgentShared
// Blueprint: | `ShellAskBar.swift` | `ShellAskBar`: the line under every page but Chat that sends the user's words about it, then follows that turn |

struct ShellAskBar: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let page: String
    @State private var openIssue: String?
    @FocusState private var focused: Bool

    private var subject: String { "ask-bar/" + page }
    /// The user's typing here keeps the window on this page for the rest of a running turn (`FaceFollows`).
    private var text: Binding<String> {
        let draft = appModel.editBinding(subject, seed: "")
        return Binding(get: { draft.wrappedValue }, set: {
            let typed = $0 != draft.wrappedValue
            draft.wrappedValue = $0
            if typed { FaceFollows.shared.personTyped() }
        })
    }
    private var placeholder: String {
        let name = appModel.agentDisplayName
        return name.isEmpty ? "Tell me what to change here" : "Tell \(name) what to change here"
    }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: NativeAgentShellLayout.composerRadius, style: .continuous) }

    var body: some View {
        HouseGlassContainer(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if let openIssue {
                    ShellAskNote(text: openIssue)
                } else if let record = appModel.askBar[subject] {
                    switch record {
                    case .sending: ShellAskNote(text: "Sending…")
                    case .refused(let reason): ShellAskNote(text: reason)
                    case .sent(let sent): ShellAskedLine(sent: sent) { open(sent.session) }
                    }
                }
                TextField(placeholder, text: text)
                    .textFieldStyle(.plain)
                    .font(ShellType.label)
                    .focused($focused)
                    .onSubmit { send() }
                    .accessibilityLabel(placeholder)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .houseSurface(in: shape)
            .overlay {
                shape
                    .strokeBorder(NativeAgentShell.text, lineWidth: focused ? 2 : 0)
                    .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: focused)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func send() {
        let draft = subject
        let words = text.wrappedValue
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .sending? = appModel.askBar[draft] { return }
        guard !trimmed.isEmpty else { return }
        guard let message = message(trimmed) else {
            appModel.askBar[draft] = .refused("I can't tell which page this is yet, so nothing was sent. Your words are still here.")
            return
        }
        let session = appModel.activeChatSessionId
        let turn = appModel.turnFace(for: session)
        openIssue = nil
        appModel.askBar[draft] = .sending(words: words)
        appModel.clearEditDraft(draft)
        Task { @MainActor in
            switch await appModel.startActiveChatTurn(message, expectedSessionId: session) {
            case .accepted(let accepted):
                appModel.askBar[draft] = .sent(.init(session: accepted, before: turn?.turnID, joined: turn?.isRunning == true))
            case .rejected(let reason):
                // Only this send writes the record while it is in flight, so it still holds the words. Whatever was typed meanwhile stays
                // after them.
                guard case .sending(let held)? = appModel.askBar[draft] else { return }
                let typed = appModel.editDraft(draft, seed: "")
                appModel.setEditDraft(typed.isEmpty ? held : held + " " + typed, for: draft)
                appModel.askBar[draft] = .refused(reason + " Your words are back in the bar.")
            }
        }
    }

    /// The user's words led by what they are about: the page the window's scene report names, and what that page's own face says it has
    /// open when its link is a link to this page. Every title is one line of at most 80 characters. A control phrase is sent as typed.
    private func message(_ words: String) -> String? {
        if UserMessageIntentSignals.isControlHandoff(words) || UserMessageIntentSignals.isTakeOver(words) { return words }
        guard case .string(let id)? = ApplicationLifetime.shared.visiblePageInput?["page"],
              let name = QuietPages.page(named: id)?.title else { return nil }
        let title = PartFace.oneLine(name, limit: 80)
        if let opened = appModel.face.slot(.page(id)).value(as: PartFaceSnapshot.self)?.drawnFace?.opened,
           case .page(let target, let item)? = FaceLink(opened.link), target == id,
           item.map({ !$0.contains(where: \.isWhitespace) && $0.count <= 120 }) != false {
            let link = "page:" + id + (item.map { "/" + $0 } ?? "")
            return "About \(title) · \(PartFace.oneLine(opened.title, limit: 80)) (\(link)): \(words)"
        }
        return "About \(title) (page:\(id)): \(words)"
    }

    private func open(_ session: String) {
        Task { @MainActor in
            do { try await MacFaceLinks.follow(FaceDestination(page: "chat", item: nil, session: session, message: nil), appModel: appModel) }
            catch { openIssue = error.localizedDescription }
        }
    }
}

enum AskBarRecord: Equatable {
    case sending(words: String)
    case sent(AskBarSent)
    case refused(String)
}

struct AskBarSent: Equatable {
    let session: String
    let before: String?
    let joined: Bool
}

private struct ShellAskNote: View {
    let text: String
    var body: some View {
        Text(text).font(ShellType.caption).foregroundStyle(NativeAgentShell.secondary).lineLimit(1)
    }
}

private struct ShellAskedLine: View {
    @Environment(AppModel.self) private var appModel
    let sent: AskBarSent
    let open: () -> Void

    private struct TurnSummary: Equatable {
        let approvalAct: String?
        let isRunning: Bool
        let turnID: String?
        let doing: String?

        init?(_ turn: TurnFace?) {
            guard let turn else { return nil }
            if let approval = turn.card?.approval, approval.isActionable {
                approvalAct = approval.act
                isRunning = turn.isRunning
                turnID = turn.turnID
                doing = nil
            } else if turn.isRunning {
                approvalAct = nil
                isRunning = true
                turnID = turn.turnID
                doing = WorkPaneFace.stepsLine(turn)
            } else {
                return nil
            }
        }
    }

    var body: some View {
        let summary = appModel.turnPart("askBarTurn", for: sent.session, TurnSummary.init)
        let line = Self.line(summary, sent: sent)
        HStack(spacing: 6) {
            if line.needsYou {
                Circle().fill(NativeAgentShell.needsYou).frame(width: 7, height: 7).accessibilityHidden(true)
            }
            Text(line.text)
                .font(ShellType.caption)
                .foregroundStyle(NativeAgentShell.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open chat", action: open)
                .buttonStyle(.plain)
                .font(ShellType.captionMedium)
                .foregroundStyle(NativeAgentShell.secondary)
        }
        .accessibilityElement(children: .contain)
    }

    /// An approval waiting on the user in that conversation; else a turn running there, in the Steps line's words, led by "I'll read
    /// this as I finish what I'm on" while the turn that was running at Return still runs; else "Sent." It never says how a turn ended:
    /// the line cannot know which turn the words became.
    private static func line(_ summary: TurnSummary?, sent: AskBarSent) -> (text: String, needsYou: Bool) {
        if let act = summary?.approvalAct {
            return ("I need your OK in our chat: " + act, true)
        }
        if let summary, summary.isRunning, let doing = summary.doing {
            return (sent.joined && summary.turnID == sent.before ? "I'll read this as I finish what I'm on · " + doing : doing, false)
        }
        return ("Sent.", false)
    }
}
