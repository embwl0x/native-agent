import SwiftUI
import NativeAgentShared
import Foundation
// Blueprint: | `AgentPresence.swift` | Agent presence card: the agent's name, its living mark and what it is doing, in words of the agent's one activity reading, turning still when it does; where the live sidebar asks for it, the quiet card's line is the newest question waiting on the user, a sibling control that opens that matter's Inbox row in its own detail sheet (in the HUD too, where the card's own tap is Places and says so to accessibility, with whether they are open and a hint that matches); the card's tap wears `.shellPlain`'s hover and press in the card's own shape |

struct SimpleAgentCard: View {
    let selected: Bool
    let chat: (() -> Void)?
    let asks: Bool
    let places: Bool
    let placesOpen: Bool
    @Environment(AppModel.self) private var appModel
    @State private var question: InboxItemRecord?
    @State private var actionFlight = InboxRowActionFlight()

    init(selected: Bool, chat: (() -> Void)? = nil, asks: Bool = false, places: Bool = false, placesOpen: Bool = false) {
        self.selected = selected
        self.chat = chat
        self.asks = asks
        self.places = places
        self.placesOpen = placesOpen
    }

    static let radius = ShellRadius.card

    private struct Said: Equatable {
        let activity: AgentActivity
        let detail: String?
        let step: String?
        let partner: String?

        init?(_ turn: TurnFace?) {
            guard let turn, turn.isRunning, turn.phase?.isTerminal != true,
                  let activity = AgentActivity.turn(turn) else { return nil }
            self.activity = activity
            detail = turn.card?.detail
            step = turn.steps.contains(where: \.isRunning) ? detail : nil
            let partner = turn.card?.delegateName ?? ""
            self.partner = turn.phase == .delegation && !partner.isEmpty ? partner : nil
        }

        func line(at instant: Date) -> String {
            switch activity.kind(at: instant) {
            case .stopping: "Stopping…"
            case .needsYou: detail ?? "Waiting on you"
            case .still: "No movement"
            case .trouble: detail ?? "Something went wrong"
            case .acting: step ?? partner.map { "Working · with \($0)" } ?? detail ?? "Working"
            case .writing: "Replying…"
            case .thinking: "Thinking…"
            case .rest: detail ?? "Waiting"
            }
        }
    }

    private func doing(_ said: Said?, at instant: Date) -> (text: String, waiting: Bool, question: String?) {
        if let said { return (said.line(at: instant), said.activity.kind == .needsYou, nil) }
        if asks, let asking = appModel.countPart("inbox.asking", { $0?.inbox.asking }) { return (asking.title, true, asking.id) }
        let waiting: Bool? = appModel.countPart("deskWaiting.presence") { face in
            guard let count = face?.deskWaiting, count.isAvailable, let value = count.value else { return nil }
            return value > 0
        }
        guard let waiting else { return ("Attention unavailable", false, nil) }
        return waiting ? ("Waiting on you", true, nil) : ("Here", false, nil)
    }

    private func show(_ id: String) {
        question = appModel.countPart("inbox.row.\(id)") { $0?.inbox.rows.first { $0.id == id } }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Self.radius, style: .continuous) }

    var body: some View {
        let said = appModel.turnPart("presenceLine", for: appModel.activeChatSessionId, Said.init)
        TimelineView(said?.activity.schedule ?? AgentActivity(.rest).schedule) { context in
            card(doing(said, at: context.date))
        }
    }

    private func card(_ line: (text: String, waiting: Bool, question: String?)) -> some View {
        let name = appModel.agentDisplayName
        return HouseGlassContainer(spacing: 0) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                HStack(spacing: NativeAgentSpacing.md) {
                    AgentMarkAlive()
                        .frame(width: NativeAgentShellLayout.avatarSize, height: NativeAgentShellLayout.avatarSize)
                        .padding(-NativeAgentSpacing.sm)
                    Text(name)
                        .font(ShellType.agentName)
                        .foregroundStyle(ShellInk.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(chat == nil)
                if let id = line.question {
                    Button { show(id) } label: { lineView(line).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true)
                } else {
                    lineView(line).allowsHitTesting(chat == nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, NativeAgentSpacing.md)
            .padding(.vertical, NativeAgentSpacing.md)
            .background {
                if let chat {
                    Button(action: chat) { Color.clear }
                        .buttonStyle(.shellPlain)
                        .clipShape(shape)
                }
            }
            .background { shape.fill(selected ? NativeAgentShell.softFill : .clear) }
            .background { ThinkingGlow(kind: .shimmer, cornerRadius: Self.radius, wholeTurn: true) }
            .houseSurface(in: shape)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(places ? "Places" : "\(name). \(line.text)")
        .accessibilityValue(places ? "\(placesOpen ? "open" : "closed"). \(name). \(line.text)" : "")
        .accessibilityHint(places ? (placesOpen ? "Closes my places" : "Opens my places") : "Opens the chat with \(name)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityActions {
            if let chat { Button(places ? "Places" : "Open the chat with \(name)", action: chat) }
            if let id = line.question { Button("Open what \(name) is asking") { show(id) } }
        }
        .popover(item: $question) { item in
            InboxItemDetailSheet(item: item, actionFlight: actionFlight, onClose: { if question?.id == item.id { question = nil } })
        }
    }

    private func lineView(_ line: (text: String, waiting: Bool, question: String?)) -> some View {
        HStack(spacing: NativeAgentShellLayout.dotGap) {
            if line.waiting { NeedsYouDot() }
            Text(line.text)
                .font(ShellType.label)
                .foregroundStyle(ShellInk.quiet)
                .lineLimit(1)
        }
    }
}
