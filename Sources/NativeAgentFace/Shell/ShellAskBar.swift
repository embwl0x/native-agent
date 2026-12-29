import AppKit
import SwiftUI
import NativeAgentShared
// Blueprint: | `ShellAskBar.swift` | `ShellAskBar`: one line of glass at the foot of each page but Chat. The page and each opened thing (`AskBarOpening`) have their own address (`AskBarAddress`) for words, files, hand and follow-up. The page can resume an item's draft by title even when the item is gone. A question keeps its own words until answered, Escape gives the bar's back. `ShellAskedLine` leads to the saved answer or the question and shows progress, refusal, failure, stop or uncertainty, also under a row that asked |

struct AskBarOpening: PreferenceKey {
    static let defaultValue: [String: PartFace.Opened] = [:]
    static func reduce(value: inout [String: PartFace.Opened], nextValue: () -> [String: PartFace.Opened]) {
        value.merge(nextValue()) { _, next in next }
    }
}

struct AskBarAddress {
    let page: String
    let id: String?
    let opened: PartFace.Opened?
    let link: String?

    init(page: String, id: String?, opened: PartFace.Opened?) {
        self.page = page
        self.id = id
        if let opened, case .page(let target, let item?)? = FaceLink(opened.link), target == id {
            self.opened = .init(link: opened.link, title: PartFace.oneLine(opened.title, limit: 80))
            link = !item.contains(where: \.isWhitespace) && !item.contains("]") && item.count <= 120 ? opened.link : nil
        } else {
            self.opened = nil
            link = id.map { "page:" + $0 }
        }
    }

    var place: String { "ask-bar/" + page + (opened.map { "/" + $0.link } ?? "") }
}

struct ShellAskBar: View {
    let address: AskBarAddress
    @State private var resumed: AskBarAddress?

    var body: some View {
        let current = resumed ?? address
        ShellAskLine(address: current, resumed: $resumed)
            .id(current.place)
    }
}

private struct ShellAskLine: View {
    @Environment(AppModel.self) private var appModel
    let address: AskBarAddress
    @Binding var resumed: AskBarAddress?
    @State private var openIssue: String?
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    private var place: String { address.place }
    private var subject: String { hand.thing?.asked.map(SentMessage.answerPlace) ?? place }
    private var hand: ConversationHand { appModel.hands[place] }
    private var placeholder: String { hand.thing?.asked == nil ? "Tell me what to change here" : "Your answer" }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: NativeAgentShellLayout.composerRadius, style: .continuous) }

    var body: some View {
        let subject = self.subject
        let draft = appModel.composerDraft(for: subject)
        return HouseGlassContainer(spacing: 0) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                if let openIssue {
                    ShellAskNote(text: openIssue)
                } else if let held = appModel.readiness(in: subject, to: appModel.activeChatSessionId).reason {
                    ShellAskNote(text: held)
                } else if let sent = appModel.askBar[subject] {
                    ShellAskedLine(sent: sent) { open(sent.session, at: sent.anchor) }
                }
                if subject == place, draft.hasVisibleText || resumed != nil {
                    ShellAskNote(text: title)
                }
                ComposerHand(session: place, files: subject, focused: focused, goTo: goTo) {
                    HStack {
                        ShellAskField(draft: draft, placeholder: placeholder, focused: $focused) { send(draft) }
                        drafts
                    }
                }
            }
            .padding(.horizontal, NativeAgentSpacing.lg)
            .padding(.vertical, NativeAgentSpacing.sm)
            .houseSurface(in: shape)
            .shellFocusRing(shape, focused: focused)
        }
        .onChange(of: address.opened, initial: true) { _, opened in
            guard let opened, appModel.askDrafts[place] != opened else { return }
            if opened.title.isEmpty, appModel.askDrafts[place] != nil { return }
            appModel.askDrafts[place] = opened
            appModel.picture.keepWords(in: place)
        }
        .onChange(of: hand.thing) { appModel.picture.keepWords(in: place) }
        .background {
            ShellAskBarPlace(bar: bar)
            if isEnabled, let thing = hand.thing, focused || thing.byName { FaceEscape(holder: hand) }
        }
    }

    private var bar: ShellAskBarPlace.Bar? {
        guard isEnabled else { return nil }
        return ShellAskBarPlace.Bar(hand: hand) { focused = true }
    }

    private var title: String {
        if let opened = address.opened {
            if !opened.title.isEmpty { return opened.title }
            if let saved = appModel.askDrafts[place], !saved.title.isEmpty { return saved.title }
            return "Untitled item"
        }
        return address.id.flatMap(QuietPages.page(named:))?.title ?? address.page
    }

    private var others: [AskBarAddress] {
        appModel.askDrafts.compactMap { key, opened -> AskBarAddress? in
            guard key.hasPrefix(place + "/") else { return nil }
            let held = appModel.hands.holds(key) && appModel.hands[key].thing?.asked == nil
            guard held || appModel.isWriting(in: key) else { return nil }
            let draft = AskBarAddress(page: address.page, id: address.id, opened: opened)
            return draft.place == key ? draft : nil
        }.sorted { $0.place < $1.place }
    }

    @ViewBuilder private var drafts: some View {
        if resumed != nil {
            Button("Back to page") { resumed = nil }
                .buttonStyle(.shellPlain).font(ShellType.captionMedium)
        } else if address.opened == nil {
            let choices = others
            if !choices.isEmpty {
                Menu("Drafts") {
                    ForEach(choices, id: \.place) { choice in
                        if let opened = choice.opened {
                            Button(opened.title.isEmpty ? "Untitled item" : opened.title) { resumed = choice }
                        }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize().font(ShellType.captionMedium)
            }
        }
    }

    private func send(_ draft: ChatComposerDraft) {
        let session = appModel.activeChatSessionId
        guard draft.sessionId == subject, appModel.readiness(in: subject, to: session) == .ready else { return }
        let submitted = appModel.submission(in: draft.sessionId)
        let opening: String
        if hand.thing?.kind == .item || UserMessageIntentSignals.isControlHandoff(submitted.snapshot.text) || UserMessageIntentSignals.isTakeOver(submitted.snapshot.text) {
            opening = ""
        } else if let link = address.link {
            opening = "[\(link)] "
        } else {
            draft.hold(because: "I can't identify this page or item.")
            return
        }
        openIssue = nil
        appModel.sendComposer(submitted, holding: hand.reserve(), before: opening, to: session, askedFrom: place)
    }

    private func goTo(_ held: InHand) {
        if !MacFaceLinks.goTo(held) { open(appModel.activeChatSessionId, at: held.message) }
    }

    private func open(_ session: String, at message: String?) {
        Task { @MainActor in
            do { try await MacFaceLinks.follow(FaceDestination(page: "chat", item: nil, session: session, message: message?.isEmpty == true ? nil : message)) }
            catch { openIssue = error.localizedDescription }
        }
    }
}

private struct ShellAskField: View {
    let draft: ChatComposerDraft
    let placeholder: String
    @FocusState.Binding var focused: Bool
    let onSend: () -> Void
    @Environment(\.composerTakes) private var takes
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        TextField(placeholder, text: draft.textBinding)
            .textFieldStyle(.plain)
            .font(ShellType.composer)
            .focused($focused)
            .onSubmit(onSend)
            .accessibilityLabel(placeholder)
            .background {
                ComposerKeys(draft: draft, active: isEnabled && focused, breaksLines: false, move: { _ in false }, onPaste: takes?.callAsFunction)
            }
    }
}

struct AskBarSent: Codable, Equatable, Sendable {
    var session: String
    let message: String
    let answers: Bool
    var spot: InHand.Spot?
    var markedVersion: String?
    var newest: String?
    var turn: String?
    var answer: String?
    var answerIssue: String?
    var accepted = false
    var refused = false
    var end: TurnPresentationPhase?

    var anchor: String? { refused ? nil : answer ?? message }

    func isDue(after was: String?) -> Bool { end == nil || was != nil && was == newest }
}

private struct ShellAskNote: View {
    let text: String
    var body: some View {
        Text(text).font(ShellType.caption).foregroundStyle(ShellInk.quiet).lineLimit(1)
    }
}

struct ShellAskedLine: View {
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
        let going = appModel.chatSent[sent.session]?.contains { $0.id == sent.message && $0.standing == .sending } == true
        let line = Self.line(summary, sent: sent, going: going)
        let refused = sent.refused ? appModel.chatSent.values.joined().first { $0.id == sent.message } : nil
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            HStack(spacing: NativeAgentShellLayout.dotGap) {
                if line.needsYou { NeedsYouDot() }
                Text(refused?.held?.words ?? line.text)
                    .lineLimit(refused == nil ? 1 : 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if let refused { Button("Try again") { appModel.resolveSent(refused.id, by: .sendAgain) } }
                    Button(sent.refused ? "Open chat" : sent.answer == nil ? "Open question" : "Open answer", action: open)
                }
                .font(ShellType.captionMedium)
                .buttonStyle(.shellPlain)
            }
            if let refused { Text("\u{201C}" + refused.text + "\u{201D}").lineLimit(2).textSelection(.enabled) }
        }
        .modifier(FaceObservation(demand: sent.session.isEmpty ? nil : .key(.turn(session: sent.session))))
        .font(ShellType.caption)
        .foregroundStyle(ShellInk.quiet)
        .accessibilityElement(children: .contain)
    }

    private static func line(_ summary: TurnSummary?, sent: AskBarSent, going: Bool) -> (text: String, needsYou: Bool) {
        if going { return ("Sending…", false) }
        if sent.refused { return ("Didn't go. It's in our chat, with why.", false) }
        let went = switch sent.end {
        case .failed: "That reached me, but my turn failed."
        case .canceled: "That reached me, but my turn was stopped."
        case .outcomeUnknown: "That reached me, but I can't tell how my turn ended."
        default: sent.answerIssue ?? (sent.answers ? "Your answer went." : "")
        }
        guard sent.end == nil || sent.end == .waitingOnPerson,
              let summary, let shown = summary.turnID, shown == sent.turn else { return (went, false) }
        if let act = summary.approvalAct { return ("I need your OK in our chat: " + act, true) }
        if summary.isRunning, let doing = summary.doing { return (doing, false) }
        return (went, false)
    }
}
