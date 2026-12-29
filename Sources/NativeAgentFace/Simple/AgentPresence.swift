import SwiftUI
import NativeAgentShared
import Foundation
// Blueprint: | `AgentPresence.swift` | Agent presence card: the agent's name, its living mark and what it is doing, in words of the agent's one activity reading, turning still when it does, or, when no turn runs, what is still out and when it is next due, a press on it going to the words it was said in, and "Here" only when nothing is; while the user's words name one thing the app holds, that thing as it stands, a made piece with its picture; where the live sidebar asks for it, the quiet card's line is the newest matter waiting on the user, a sibling control that opens it, or the card of what they don't know yet when more is there, and with nothing waiting the newest news on Today or the HUD's morning offer, opening that card (in the HUD too, where the card is two controls: its mark opens the chat and the rest of it is Places, saying so to accessibility with whether they are open); the card's tap wears `.shellPlain`'s hover and press in the card's own shape |

struct SimpleAgentCard: View {
    let selected: Bool
    let chat: (() -> Void)?
    let asks: Bool
    let hud: InHUD?
    @Environment(\.faceDrawing) private var drawing
    @Environment(AppModel.self) private var appModel
    @State private var press = WaitingPress()
    @State private var activityTarget: WorkDetailTarget?

    init(selected: Bool, chat: (() -> Void)? = nil, asks: Bool = false, hud: InHUD? = nil) {
        self.selected = selected
        self.chat = chat
        self.asks = asks
        self.hud = hud
    }

    struct InHUD {
        let open: Bool
        let focus: AccessibilityFocusState<Bool>.Binding
        let chat: () -> Void
    }

    static let radius = ShellRadius.card
    private static let picture: CGFloat = 36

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

        var line: String {
            switch activity.kind {
            case .stopping: "Stopping…"
            case .needsYou: detail ?? "Waiting on you"
            case .still: "No movement"
            case .trouble: detail ?? "Something went wrong"
            case .acting: step ?? partner.map { "Working · with \($0)" } ?? detail ?? "Working"
            case .writing: "Replying…"
            case .thinking: "Thinking…"
            case .rest, .hearing: detail ?? "Waiting"
            }
        }
    }

    private func doing(_ said: Said?) -> Line {
        if let named = appModel.writing.named[appModel.activeChatSessionId] {
            return Line(text: named.line, waiting: named.waits, link: named.link, follows: "Open it", piece: named.piece)
        }
        if let said { return Line(text: said.line, waiting: said.activity.kind == .needsYou) }
        let list = appModel.waitingList
        if let newest = list.matters.first {
            return Line(text: asks ? newest.title : "Waiting on you", waiting: true, asks: asks,
                        opens: press.only(appModel) != nil ? "Open what \(appModel.agentDisplayName) is asking" : "Open what's new. " + (list.words ?? ""))
        }
        if let words = list.words { return Line(text: words) }
        guard list.isRead else { return Line(text: "Checking what waits on you…") }
        let shown = HUDController.shared.replyShown
        let answered = hud != nil && shown != nil && shown == HUDController.shared.replyWaiting ? appModel.activeChatSessionId : nil
        if let news = appModel.news?.line(besideAnswerIn: answered) { return Line(text: news, asks: asks, opens: "Open what's new. " + news) }
        if hud != nil, HUDController.shared.morningOffered { return Line(text: "Today", asks: true, opens: "Open Today’s news") }
        guard let presence = appModel.countPart("presence", { $0?.presence }) else { return Line(text: "Checking what's still out…") }
        return Line(text: presence.line, link: presence.link)
    }

    private struct Line {
        let text: String
        var waiting = false
        var asks = false
        var opens = ""
        var link: String?
        var follows = "Go to where this was said"
        var piece: FaceMakeVersion?
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Self.radius, style: .continuous) }

    var body: some View {
        let said = appModel.turnPart("presenceLine", for: appModel.activeChatSessionId, Said.init)
        card(doing(said)).workDetail($activityTarget)
    }

    private func card(_ line: Line) -> some View {
        let name = appModel.agentDisplayName
        return HouseGlassContainer(spacing: 0) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                HStack(spacing: NativeAgentSpacing.md) {
                    if let hud {
                        Button(action: hud.chat) { mark.contentShape(Circle()) }
                            .buttonStyle(.plain)
                            .help("Open the chat")
                            .accessibilityLabel("Chat")
                            .accessibilityHint("Opens the chat with \(name), ready to type")
                            .padding(-NativeAgentSpacing.sm)
                    } else {
                        mark.padding(-NativeAgentSpacing.sm).allowsHitTesting(chat == nil)
                    }
                    Text(name)
                        .font(ShellType.agentName)
                        .foregroundStyle(ShellInk.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .allowsHitTesting(chat == nil)
                        .accessibilityHidden(hud != nil)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if line.asks {
                    Button { press.press(appModel) } label: { lineView(line).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true)
                } else if let link = line.link {
                    Button { follow(link) } label: { lineView(line).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .help(line.follows)
                        .accessibilityHidden(true)
                } else {
                    lineView(line).allowsHitTesting(chat == nil).accessibilityHidden(hud != nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, line.piece == nil ? 0 : Self.picture + NativeAgentSpacing.sm)
            .padding(.horizontal, NativeAgentSpacing.md)
            .padding(.vertical, NativeAgentSpacing.md)
            .overlay(alignment: .trailing) {
                if drawing.shown, let piece = line.piece {
                    MadePicture(version: piece, size: CGSize(width: Self.picture, height: Self.picture))
                        .clipShape(RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous))
                        .padding(.trailing, NativeAgentSpacing.md)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(NativeAgentMotion.pop())
                }
            }
            .background {
                if let chat {
                    let tap = Button(action: chat) { Color.clear }
                        .buttonStyle(.shellPlain)
                        .clipShape(shape)
                    if let hud {
                        tap.accessibilityLabel("Places")
                            .accessibilityValue("\(hud.open ? "open" : "closed"). \(name). \(line.text)")
                            .accessibilityHint(hud.open ? "Closes my places" : "Opens my places")
                            .accessibilityFocused(hud.focus)
                            .accessibilityActions { asking(line) }
                    } else {
                        tap
                    }
                }
            }
            .background { shape.fill(selected ? NativeAgentShell.softFill : .clear) }
            .background { ThinkingGlow(kind: .shimmer, cornerRadius: Self.radius, wholeTurn: true) }
            .houseSurface(in: shape)
        }
        .modifier(SaidWhole(on: hud == nil, label: "\(name). \(line.text)", hint: "Opens the chat with \(name)", selected: selected) {
            if let chat { Button("Open the chat with \(name)", action: chat) }
            asking(line)
        })
        .waitingPopover(press, edge: .top)
        .onChange(of: press.shown) { _, shown in
            if shown, hud != nil { HUDController.shared.morningOffered = false }
        }
        .waitingLands(on: press, when: hud != nil)
    }

    private var mark: some View {
        AgentMarkAlive().frame(width: NativeAgentShellLayout.avatarSize, height: NativeAgentShellLayout.avatarSize)
    }

    @ViewBuilder private func asking(_ line: Line) -> some View {
        if line.asks { Button(line.opens) { press.press(appModel) } }
        if let link = line.link { Button(line.follows) { follow(link) } }
    }

    private func follow(_ link: String) {
        Task {
            do { try await MacFaceLinks.followOwn(link, appModel) { activityTarget = $0 } }
            catch { SystemToastCenter.shared.push(info: error.localizedDescription) }
        }
    }

    private struct SaidWhole<Actions: View>: ViewModifier {
        let on: Bool
        let label: String
        let hint: String
        let selected: Bool
        @ViewBuilder let actions: Actions

        func body(content: Content) -> some View {
            if on {
                content.accessibilityElement(children: .combine).accessibilityLabel(label).accessibilityHint(hint)
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityActions { actions }
            } else {
                content.accessibilityElement(children: .contain)
            }
        }
    }

    private func lineView(_ line: Line) -> some View {
        HStack(spacing: NativeAgentShellLayout.dotGap) {
            if line.waiting { NeedsYouDot() }
            Text(line.text)
                .font(ShellType.label)
                .foregroundStyle(ShellInk.quiet)
                .lineLimit(1)
                .contentTransition(.opacity)
        }
    }
}
