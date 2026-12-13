import SwiftUI
import NativeAgentShared
import Foundation
// Blueprint: | `AgentPresence.swift` | Agent presence card: the agent's name, its living mark and what it is doing, from shared turn state; where the live sidebar asks for it, the quiet card's line is the newest question waiting on the user, a sibling control that opens that matter's Inbox row in its own detail sheet (in the HUD too, where the card's own tap is Places and says so to accessibility) |

struct SimpleAgentCard: View {
    let selected: Bool
    let chat: (() -> Void)?
    let asks: Bool
    let places: Bool
    @Environment(AppModel.self) private var appModel
    @State private var question: InboxItemRecord?
    @State private var actionFlight = InboxRowActionFlight()

    init(selected: Bool, chat: (() -> Void)? = nil, asks: Bool = false, places: Bool = false) {
        self.selected = selected
        self.chat = chat
        self.asks = asks
        self.places = places
    }

    static let radius = ShellRadius.card

    static let nameFont = ShellType.scaled(ShellType.displaySize, weight: .semibold, design: .serif)

    private struct TurnLine: Equatable {
        let text: String
        let waiting: Bool

        init?(_ turn: TurnFace?) {
            guard let turn else { return nil }
            if turn.steps.contains(where: \.isRunning) || turn.phase == .waiting || turn.phase == .retrying || turn.phase == .blocked,
               let detail = turn.card?.detail {
                (text, waiting) = (detail, turn.card?.approval?.isActionable == true)
            } else if turn.isWorking, turn.phase == .delegation, let partner = turn.card?.delegateName, !partner.isEmpty {
                (text, waiting) = ("Working · with \(partner)", false)
            } else if turn.isThinking {
                (text, waiting) = ("Thinking…", false)
            } else {
                return nil
            }
        }
    }

    private var doing: (text: String, waiting: Bool, question: String?) {
        if let line = appModel.turnPart("presenceLine", for: appModel.activeChatSessionId, TurnLine.init) { return (line.text, line.waiting, nil) }
        if appModel.isBusy || appModel.isChatStreaming { return ("Replying…", false, nil) }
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
        let name = appModel.agentDisplayName
        let line = doing
        HouseGlassContainer(spacing: 0) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                HStack(spacing: NativeAgentSpacing.md) {
                    AgentMarkAlive()
                        .frame(width: 30, height: 30)
                        .padding(-8)
                    Text(name)
                        .font(Self.nameFont)
                        .foregroundStyle(NativeAgentShell.text)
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
                    Button(action: chat) { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                }
            }
            .background { shape.fill(selected ? NativeAgentShell.softFill : .clear) }
            .background { ThinkingGlow(kind: .shimmer, cornerRadius: Self.radius, wholeTurn: true) }
            .houseSurface(in: shape)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(places ? "Places" : "\(name). \(line.text)")
        .accessibilityValue(places ? "\(name). \(line.text)" : "")
        .accessibilityHint(places ? "Opens the places" : "Opens the chat with \(name)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityActions {
            if let chat { Button(places ? "Places" : "Open the chat with \(name)", action: chat) }
            if let id = line.question { Button("Open what \(name) is asking") { show(id) } }
        }
        .sheet(item: $question) { item in
            InboxItemDetailSheet(item: item, actionFlight: actionFlight, onClose: { question = nil })
                .presentationDetents([.medium, .large])
        }
    }

    private func lineView(_ line: (text: String, waiting: Bool, question: String?)) -> some View {
        HStack(spacing: NativeAgentSpacing.xs) {
            if line.waiting {
                Circle().fill(NativeAgentShell.needsYou).frame(width: 6, height: 6)
            }
            Text(line.text)
                .font(ShellType.label)
                .foregroundStyle(NativeAgentShell.secondary)
                .lineLimit(1)
        }
    }
}
