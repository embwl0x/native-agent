// Blueprint: | `HUDPanes.swift` | The HUD pane views: presence card with its places unfolding out of it as one surface (the card's own carried by it; two controls, its mark opening the chat and the rest of it the places, named Places to accessibility with whether they are open, its accessibility escape folding them and accessibility focus returned to it when kept places fold; the view modes a row beside Lock layout, itself a row on the shared row button, with a line under it while the saved layout cannot be read; the place marked the one the page pane shows, a peek's before the kept page; Agents and Helpers unfolding and folding inside it, `HUDPlacesFold`: their rows measured, the card's window held while the fold's height and words are driven from their live values on the animator and glide the places' unfold uses, a cross-fade under Reduce Motion) and, as Simple's card does, the newest question waiting on the user on its line, which opens that question's own detail, the lines of what rests in the card under it (`HUDWatchLines`, coming and going on that same fold, and under them the one line while no body is there, `HUDAwayLine`), the first waiting answer in the open conversation told to the HUD (`HUDReplies`); chat with a reading position per conversation, its bar only at full size, a quiet strip at its top when small that moves it, and small's own Open under the pointer (the one reader of a message reveal while shown, which opens it full, its composer seen as hidden while away), the app's notices over it, the restore failure with its retry when no conversation is open, its conversation menu (New chat first, the open one ticked), Small, which gives the card its chat back as a double-click on the bar does, and Fold (an approval waiting on the user takes the menu's place); the page, the Work pane (a thing looked at, shown only for the open conversation and closed when the conversation changes, Make or Sense) and the command palette (the shell's one `CommandPaletteView` on one pane glass); and each of the agent's pane windows: a live pane, a still that takes no input until the body says it is out to the desktop or it came out of the card, and closed when it goes back, whose Close is its own Close lever's tap and the control `pane close` names (a view out of the card says Put back there and goes back), or the page it was kept as, whose Close hides it; one whose shown presentation turns leaving is closed through that same Close as soon as the user has no hold of it (`HUDController.owes`), once for the revision that turned leaving, a refusal shown on the pane; it tells the controller, as the window it draws in, the presentation its slot publishes and its drawing: its bar's and its body's heights once both were measured for that revision at one width; a live pane's glass its own look over the HUD's when its presentation carries one, a kept page's the look it was kept with; all under one bar (`HUDPaneBar`), led by the place's tabs where it has them and by a contact's or helper's own line over their thread; the page, the chat and each of the agent's panes stage a destination they open in place on the stage the controller keeps for that pane (`PageSheetStage.hud()`) |

import NativeAgentShared
import SwiftUI

struct HUDPresencePane: View {
    @Environment(\.faceDrawing) private var drawing
    @State private var card: CGFloat = 0
    @AccessibilityFocusState private var opener: Bool
    @FacePreference(SimpleViewMode.key) private var view = SimpleViewMode.hud

    var body: some View {
        let hud = HUDController.shared
        let shown = hud.placesShown
        let up = hud.growsUp.contains(.presence)
        VStack(alignment: .leading, spacing: 0) {
            if shown, up { dropdown(up: true) }
            VStack(alignment: .leading, spacing: 0) {
                SimpleAgentCard(selected: false, chat: { hud.togglePlaces() }, asks: true,
                                hud: .init(open: hud.placesOpen, focus: $opener) {
                                    hud.closePlaces()
                                    hud.showChat(focus: true)
                                })
                .environment(\.hudCarried, true)
                .accessibilityAction(.escape) { if hud.placesOpen { hud.closePlaces() } }
                .ownControl(.places)
                HUDWatchLines()
                HUDAwayLine()
            }
            .frame(width: SimpleSidebar.width)
            .contentShape(Rectangle())
            .hudGrip()
            .modifier(HUDPaneActs(pane: .presence))
            .onGeometryChange(for: CGFloat?.self, of: { [drawing = drawing.shown] in drawing ? $0.size.height : nil }) {
                if let height = $0 { card = height; hud.placesCard = height }
            }
            if shown, !up { dropdown(up: false) }
        }
        .frame(width: SimpleSidebar.width)
        .modifier(HUDUnfolding(shown: shown, up: up, card: card))
        .onGeometryChange(for: CGRect?.self, of: { [drawing = drawing.shown] in drawing ? $0.frame(in: .named(HUDGlass.space)) : nil }) {
            if let frame = $0 { hud.placesFrame = frame }
        }
        .frame(height: hud.placesHeld, alignment: up ? .bottom : .top)
        .onChange(of: hud.placesKept) { was, now in if was, !now, !hud.paletteOpen { opener = true } }
        .environment(\.layoutProfile, SimpleViewMode.simple)
        .faceObservation(.key(.layout))
        .faceObservation(.key(.contacts))
        .faceObservation(.key(.helpers))
        .modifier(HUDReplies())
    }

    private var selectedPlace: ShellSurface? {
        let hud = HUDController.shared
        let page = hud.peek ?? hud.page
        if case .place(let row)? = page { return row.surface }
        return page == nil && hud.chat != .away ? .chat : nil
    }

    private func dropdown(up: Bool) -> some View {
        let hud = HUDController.shared
        let locked = HUDMotion.locked
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            SimplePlaces(selectedPlace: selectedPlace, open: { pane in
                hud.open(thread: pane)
                hud.closePlaces()
            }, peek: { surface, pages in
                hud.peekPlace(surface, pages: pages)
            }) { surface, pages in
                hud.choose(surface, pages: pages)
                if surface == .chat { hud.closePlaces() }
            }
            HStack(spacing: NativeAgentSpacing.xs) {
                ForEach(SimpleViewMode.choices.filter { $0 != SimpleViewMode.hud }, id: \.self) { mode in
                    Button(SimpleViewMode.title(mode)) { view = mode }.buttonStyle(.shellPlain)
                }
            }
            .font(ShellType.label)
            .padding(.top, NativeAgentSpacing.sm)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("View")
            .ownControl(.view)
            FacePreferenceIssue(key: SimpleViewMode.key)
            Button {
                hud.closePlaces()
                hud.toggleLock()
            } label: {
                Text(locked ? "Unlock layout" : "Lock layout").shellRowLabel().frame(minHeight: NativeAgentShellLayout.controlHeight)
            }
            .buttonStyle(.shellRow)
            .font(ShellType.label)
            if hud.layoutUnreadable {
                Text("I can't read the saved layout, so I've left it as it was. What you change here lasts until the HUD closes.")
                    .font(ShellType.caption)
                    .foregroundStyle(NativeAgentShell.trouble)
                    .fixedSize(horizontal: false, vertical: true)
                    .hudStatusWell()
            }
        }
        .padding(.horizontal, NativeAgentSpacing.md)
        .padding(up ? .top : .bottom, NativeAgentSpacing.md)
        .padding(up ? .bottom : .top, NativeAgentSpacing.xs)
        .frame(width: SimpleSidebar.width, alignment: .leading)
        .modifier(HUDPlacesFade())
    }
}

private struct HUDUnfolding: ViewModifier {
    let shown: Bool
    let up: Bool
    let card: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = HUDUnfold(card: shown ? card : 0, unfolded: shown && !reduceMotion ? HUDController.shared.placesUnfold : 1, up: up,
                              radius: SimpleAgentCard.radius)
        content
            .clipShape(shape)
            .hudGlass(in: shape)
    }
}

private struct HUDPlacesFade: ViewModifier {
    func body(content: Content) -> some View {
        let hud = HUDController.shared
        content
            .opacity(Double(hud.placesUnfold))
            .allowsHitTesting(hud.placesOpen)
            .accessibilityHidden(!hud.placesOpen)
    }
}

struct HUDPlacesFold<Content: View>: View {
    let open: Bool
    let content: Content
    @Environment(\.faceDrawing) private var drawing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var key = UUID()
    @State private var wanted = false
    @State private var mounted = false
    @State private var natural: CGFloat = 0
    @State private var height: CGFloat = 0
    @State private var seen: Double = 0
    @State private var motion: HUDPresenceAnimator?

    init(open: Bool, @ViewBuilder content: () -> Content) {
        self.open = open
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if mounted, drawing.shown {
                content
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { now in
                        natural = now
                        if wanted { follow() }
                    }
                    .frame(height: height, alignment: .top)
                    .clipped()
                    .contentShape(Rectangle())
                    .opacity(seen)
                    .allowsHitTesting(open)
                    .accessibilityHidden(!open)
            } else if mounted {
                Color.clear.frame(height: height)
            }
        }
        .onChange(of: drawing.shown) { _, now in
            if !now, let goal {
                motion?.cancel()
                settle(goal)
            }
        }
        .onChange(of: open, initial: true) { _, now in
            wanted = now
            if now { mounted = true }
            follow()
        }
        .onDisappear {
            motion?.cancel()
            motion = nil
            HUDController.shared.releasePlaces(key)
        }
    }

    private var goal: (height: CGFloat, seen: Double)? {
        guard mounted, !wanted || natural > 0 else { return nil }
        return wanted ? (natural, 1) : (0, 0)
    }

    private func follow() {
        guard let goal, goal.height != height || goal.seen != seen else { return }
        motion?.cancel()
        motion = nil
        let hud = HUDController.shared
        guard drawing.shown else { return settle(goal) }
        guard !reduceMotion, let presence = hud.panels[.presence], presence.isVisible else { return fade(to: goal) }
        hud.holdPlaces(key, growing: max(goal.height - height, 0))
        let from = (height: height, seen: seen)
        let animator = HUDPresenceAnimator(on: presence, moving: .fold, from: 0, to: 1, apply: { step in
            height = from.height + (goal.height - from.height) * step
            seen = from.seen + (goal.seen - from.seen) * Double(step)
        }) { settle(goal) }
        motion = animator
        animator.start()
    }

    private func settle(_ goal: (height: CGFloat, seen: Double)) {
        motion = nil
        height = goal.height
        seen = goal.seen
        if goal.height == 0 { unmount() }
        HUDController.shared.releasePlaces(key)
    }

    private func fade(to goal: (height: CGFloat, seen: Double)) {
        if wanted { height = goal.height }
        withAnimation(reduceMotion ? NativeAgentMotion.crossfade : nil) { seen = goal.seen } completion: {
            if seen == 0, !wanted { unmount() }
        }
    }

    private func unmount() {
        mounted = false
        natural = 0
        height = 0
        seen = 0
    }
}

private struct HUDUnfold: InsettableShape {
    var card: CGFloat
    var unfolded: CGFloat
    var up: Bool
    var radius: CGFloat
    var inward: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let outer = rect.insetBy(dx: inward, dy: inward)
        let corner = RoundedRectangle(cornerRadius: max(radius - inward, 0), style: .continuous)
        guard card > 0 else { return corner.path(in: outer) }
        let least = min(max(card - 2 * inward, 0), outer.height)
        let height = least + (outer.height - least) * min(max(unfolded, 0), 1)
        return corner.path(in: CGRect(x: outer.minX, y: up ? outer.maxY - height : outer.minY, width: outer.width, height: height))
    }

    func inset(by amount: CGFloat) -> HUDUnfold {
        var shape = self
        shape.inward += amount
        return shape
    }
}

struct HUDChatPane: View {
    static let grip: CGFloat = 20
    static let spacer = NativeAgentSpacing.md
    @Environment(AppModel.self) private var appModel
    @Environment(\.hudFeel) private var feel

    var body: some View {
        let hud = HUDController.shared
        let session = appModel.activeChatSessionId
        let shown = hud.chat != .away
        let full = hud.chatDrawn == .full
        let near = shown && !full && feel?.owns == true
        VStack(spacing: 0) {
            if full {
                HUDChatBar(sessionId: session)
            } else {
                Capsule()
                    .fill(ShellInk.quiet)
                    .frame(width: 36, height: 3)
                    .opacity(near ? 1 : 0)
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.grip)
                    .contentShape(Rectangle())
                    .hudGrip()
                    .onTapGesture(count: 2) { hud.fold() }
                    .accessibilityElement()
                    .accessibilityLabel("Chat")
                    .modifier(HUDPaneActs(pane: .chat))
            }
            ZStack(alignment: .top) {
                if let place = appModel.chatPlaces[session], let reason = place.refusal {
                    ChatPlaceRefusal(session: session, reason: reason, back: place.back)
                } else if session.isEmpty {
                    NativeEmptyState(title: "No conversation is open.", detail: "",
                                     action: ShellStateAction(title: "New chat", own: .newChat) { appModel.startConversation() })
                } else {
                    DetachedChatPanelView(sessionId: session, transcriptHandle: hud.chatTranscript)
                }
                NoticeLane(centers: [appModel.systemToasts], kinds: [.error, .warn])
                    .padding(.top, NativeAgentSpacing.xs + (hud.chatTranscript.find.isOpen ? TranscriptFindStrip.room : 0))
            }
        }
        .onChange(of: hud.chatTranscript.find.isOpen) { _, finding in if !finding { hud.hugChatSoon() } }
        .overlay(alignment: .topTrailing) {
            if !full, near, !hud.chatTranscript.find.isOpen {
                Button("Open") { hud.setChat(.full, focus: true) }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.label)
                    .hudStatusWell()
                    .padding(NativeAgentSpacing.sm)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .stagesSheets(hud.sheets(.chat))
        .faceStage(\.chatStage, shown: shown, folded: !shown)
        .hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous))
        .onChange(of: shown ? appModel.pendingChatReveal : nil, initial: true) { _, asked in
            guard let asked else { return }
            hud.setChat(.full)
            appModel.pendingChatReveal = nil
            hud.chatTranscript.reveal(asked)
        }
    }
}

private struct HUDReplies: ViewModifier {
    @Environment(AppModel.self) private var appModel

    func body(content: Content) -> some View {
        let session = appModel.activeChatSessionId
        let waiting = appModel.picture.conversations[session]?.waitingReply(in: appModel)
        let heard = HUDHeard(session: session, waiting: waiting.map(HUDReply.init))
        content
            .modifier(FaceObservation(demand: appModel.conversationDemand(session)))
            .modifier(FaceObservation(demand: .key(.sessionNavigation)))
            .onChange(of: heard, initial: true) { _, now in HUDController.shared.hear(now) }
    }
}

private struct HUDChatBar: View {
    let sessionId: String
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let approval = appModel.turnPart("hud.approvalLine", for: sessionId) { turn -> String? in
            guard let card = turn?.card, card.approval?.isActionable == true else { return nil }
            return card.title
        }
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                HUDConversationMenu(sessionId: sessionId)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(approval == nil ? 1 : 0)
                    .allowsHitTesting(approval == nil)
                    .disabled(approval != nil)
                    .accessibilityHidden(approval != nil)
                if let approval {
                    HStack(spacing: NativeAgentShellLayout.plateGap) {
                        TurnStepLine(sessionId: sessionId, line: approval, animates: true)
                    }
                    .transition(.opacity)
                }
            }
            .animation(NativeAgentMotion.crossfade, value: approval == nil)
            HUDBarControls {
                Button("Small") { HUDController.shared.keepSmall() }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.label)
                    .help("Back to the small chat")
                    .accessibilityLabel("Back to the small chat")
                Button("Fold") { HUDController.shared.fold() }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.label)
                    .help("Fold the chat to an orb where it stands")
                    .accessibilityLabel("Fold chat")
                    .ownControl(.fold)
            }
        }
        .padding(NativeAgentShellLayout.plateInsets)
        .contentShape(Rectangle())
        .hudGrip()
        .onTapGesture(count: 2) { HUDController.shared.keepSmall() }
        .modifier(HUDPaneActs(pane: .chat))
    }
}

private struct HUDConversationMenu: View {
    let sessionId: String
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let sessions = appModel.face.slot(.sessions)
        let rows = sessions.select("hud.menuRows", as: SessionListFace.self) { $0?.rows ?? [] }
        let empty = sessions.select("hud.menuEmpty", as: SessionListFace.self) { Set($0?.emptyIDs ?? []) }
        Menu {
            Button("New chat") {
                appModel.startConversation()
                HUDController.shared.showChat(focus: true)
            }
            Divider()
            ForEach(rows.filter { !empty.contains($0) || $0 == sessionId }, id: \.self) { id in
                if case .available(let name)? = appModel.chatTitle(id) {
                    Toggle(name, isOn: Binding(get: { id == sessionId }, set: { if $0 { appModel.openConversation(id) } }))
                }
            }
        } label: {
            Text(title)
                .font(ShellType.labelSemibold)
                .foregroundStyle(ShellInk.quiet)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Switch conversation or start one")
    }

    private var title: String {
        if case .available(let title)? = appModel.chatTitle(sessionId) { title } else { appModel.agentDisplayName }
    }
}

struct HUDPagePane: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let hud = HUDController.shared
        let page = hud.shown
        VStack(spacing: 0) {
            HUDPaneBar(title: hud.title(of: .page), closeLabel: "Close page", lead: lead(page)) { hud.closePage() }
            Group {
                switch page {
                case .place(let row)?: ShellPlacePage(shown: row, tabs: false) { hud.choose($0) }
                case .contact(let id)?: SimpleContactThread(contactID: id, headed: false) { back() }.id(id)
                case .helper(let id)?: SimpleHelperRuns(helperID: id, headed: false) { back() }.id(id)
                case nil: Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .stagesSheets(hud.sheets(.page))
        .hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous))
        .environment(\.layoutProfile, SimpleViewMode.simple)
        .environment(\.faceStyle, .hud)
        .faceObservation(.key(.contacts))
        .faceObservation(.key(.helpers))
    }

    private func lead(_ page: HUDPage?) -> AnyView? {
        switch page {
        case .place(let row)?: hudTabs(row, appModel: appModel)
        case .contact(let id)?: AnyView(SimpleContactLine(contactID: id) { back() })
        case .helper(let id)?: AnyView(SimpleHelperLine(helperID: id))
        case nil: nil
        }
    }

    private func back() {
        HUDController.shared.closePage()
        HUDController.shared.showChat(focus: true)
    }
}

@MainActor private func hudTabs(_ row: ShellRailRow, appModel: AppModel) -> AnyView? {
    guard let surface = row.surface else { return nil }
    let pages = surface.tabs(appModel, profile: SimpleViewMode.simple)
    guard !pages.isEmpty else { return nil }
    return AnyView(ShellSurfaceTabs(surface: surface, pages: pages, shown: row) { HUDController.shared.choose($0) }.offset(y: NativeAgentSpacing.hair))
}

struct HUDOwnPane: View {
    let key: String
    @Environment(AppModel.self) private var appModel
    @Environment(\.hudFeel) private var feel
    @State private var issue: String?
    @State private var head: ConversationPaneView.Measure?
    @State private var caption: ConversationPaneView.Measure?
    @State private var natural: ConversationPaneView.Measure?
    @State private var look: GlassLook?

    var body: some View {
        let hud = HUDController.shared
        let kept = key.hasPrefix(HUDController.keptPrefix) ? String(key.dropFirst(HUDController.keptPrefix.count)) : nil
        let snapshot = appModel.face.slot(.page(kept ?? key)).value(as: PartFaceSnapshot.self)
        let visits = hud.visits(.own(key)), stands = snapshot?.host == .desktop || snapshot?.host == .card
        let watch = visits ? HUDWatched(snapshot) : nil
        let measured = watch == nil || watch?.line.words.isEmpty == true || caption?.watch == watch
        let room = visits ? max(0, hud.visitHeight - 2 * HUDPanel.margin - HUDPanel.minSize(.own(key)).height) : 0
        let scrolls = watch?.line.words.isEmpty == false && (caption?.height ?? 0) > room
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HUDPaneBar(title: hud.title(of: .own(key)),
                           word: visits ? "Put back" : "Close", closeLabel: visits ? "Put it back in the card" : "Close pane",
                           own: kept == nil ? .paneClose : nil,
                           lead: kept.flatMap { hudTabs(.page($0), appModel: appModel) }) {
                    if visits { hud.sendBack() } else if kept == nil { retire() } else { hud.hidePane(key, from: feel) }
                }
                if let watch, !watch.line.words.isEmpty {
                    let result = Text(watch.line.words)
                        .font(ShellType.label)
                        .foregroundStyle(watch.line.tone.turns ? ShellInk.trouble : ShellInk.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, HUDPaneBar.inset)
                        .padding(.bottom, NativeAgentSpacing.sm)
                        .background { ConversationPaneView.Probe(revision: watch.showing, watch: watch) { caption = $0 } }
                    if scrolls {
                        ScrollView { result }.frame(height: room)
                    } else {
                        result
                    }
                }
                if let issue { HUDIssueLine(text: issue) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .background {
                if measured { ConversationPaneView.Probe(revision: snapshot?.version, watch: scrolls ? nil : watch) { head = $0 } }
            }
            Group {
                if let kept {
                    ShellPlacePage(shown: .page(kept), tabs: false) { hud.choose($0) }
                } else {
                    ConversationPaneView(page: key, host: snapshot?.host == .card ? .card : .desktop, touched: { hud.hold(key, from: feel) }, ended: { kept in
                        let glass = look, ending = feel
                        Task { @MainActor in HUDController.shared.paneEnded(key, kept: kept, glass: glass, from: ending) }
                    }, undrawn: { hud.undrawn(key, $0, why: $1, from: feel) })
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .stagesSheets(hud.sheets(.own(key)))
        .hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous))
        .transformEnvironment(\.hudCoat) { coat in
            if let own = kept != nil ? hud.keptGlass(key) : snapshot == nil ? look : snapshot?.glass {
                coat = HUDGlass.Coat.of(own.over(hud.glass))
            }
        }
        .onChange(of: snapshot?.glass, initial: true) { _, now in
            if kept == nil, snapshot != nil { look = now }
        }
        .environment(\.layoutProfile, SimpleViewMode.simple)
        .environment(\.faceStyle, .hud)
        .onChange(of: kept == nil ? snapshot?.version : nil, initial: true) { _, now in
            issue = nil
            hud.presented(key, now, from: feel)
        }
        .onChange(of: kept == nil && snapshot?.leaving == true ? snapshot?.version : nil) { _, leaving in
            if let leaving { hud.owes(key, from: feel) { retire(leaving: leaving) } }
        }
        .onChange(of: stands) { was, here in
            if was, !here, snapshot != nil { hud.hidePane(key, from: feel) }
        }
        .allowsHitTesting(kept != nil || snapshot == nil || stands)
        .onPreferenceChange(ConversationPaneView.Natural.self) { natural = $0 }
        .onChange(of: Self.drawing(head: head, body: natural)) { _, drawing in
            if let drawing { hud.hug(key, drawing, from: feel) }
        }
    }

    static func drawing(head: ConversationPaneView.Measure?, body: ConversationPaneView.Measure?) -> HUDPanel.Drawing? {
        guard let head, let body, head.revision == body.revision, abs(head.width - body.width) < 1 else { return nil }
        return HUDPanel.Drawing(glass: head.height + body.height, head: head.height, watch: head.watch, revision: body.revision, width: body.width)
    }

    private func retire(leaving version: String? = nil) {
        let snapshot = appModel.face.slot(.page(key)).value(as: PartFaceSnapshot.self)
        if let version, snapshot?.version != version || snapshot?.leaving != true { return }
        let revision = snapshot?.version, levers = ViewLevers(snapshot?.levers ?? [])
        guard let close = levers.close, let call = close.call else { return HUDController.shared.hidePane(key, from: feel) }
        issue = nil
        let submission = FaceActSubmission(id: UUID(), row: levers.item.row, action: close.id, value: nil, expectedCall: call)
        Task {
            let outcome = await appModel.pageDoor(page: key, open: { _ in }).act(submission)
            guard let failure = outcome.failure,
                  appModel.face.slot(.page(key)).value(as: PartFaceSnapshot.self)?.version == revision else { return }
            issue = FaceActionFeedback.message(failure, action: "close the pane")
        }
    }
}

struct HUDWorkPane: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var readIssue: String?

    var body: some View {
        let hud = HUDController.shared
        let title = hud.title(of: .work)
        VStack(spacing: 0) {
            HUDPaneBar(title: title, closeLabel: "Close " + title) { hud.closeWork() }
            if let readIssue { HUDIssueLine(text: readIssue) }
            Group {
                switch hud.work {
                case .make(let ref)?: WorkPaneMakeView(ref: ref).modifier(MadeSightHeard(hud: true))
                case .sense?:
                    if let sense = appModel.face.slot(.senseView).value(as: SenseViewFace.self) {
                        WorkPaneSenseView(presentation: sense)
                    } else if readIssue == nil {
                        ShellLoadingState(text: "Reading what I sense…")
                            .padding(.horizontal, HUDPaneBar.inset)
                            .padding(.top, NativeAgentSpacing.sm)
                    }
                case .look(let id)?:
                    WorkPaneLookView(thing: quietOffscreenRead ? nil : WorkPaneState.shared.looked(in: appModel.activeChatSessionId)).id(id)
                default: Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous))
        .environment(\.faceStyle, .hud)
        .modifier(FaceObservation(demand: hud.work == .sense ? .key(.senseView) : nil, reported: $readIssue))
        .onChange(of: appModel.activeChatSessionId) { _, now in
            guard !quietOffscreenRead else { return }
            WorkPaneState.shared.follow(now)
            if case .look? = hud.work { hud.closeWork() }
        }
    }
}

struct HUDPalettePane: View {
    var body: some View {
        let hud = HUDController.shared
        if let model = hud.palette {
            CommandPaletteView(model: model, isPresented: Binding(get: { hud.palette === model && hud.paletteOpen }, set: {
                if !$0, hud.palette === model { hud.closePalette() }
            }))
            .id(model.id)
            .hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous))
        }
    }
}

private struct HUDIssueLine: View {
    let text: String

    var body: some View {
        Text(text).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            .hudStatusWell()
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, HUDPaneBar.inset - NativeAgentSpacing.xs)
            .padding(.bottom, NativeAgentSpacing.sm)
    }
}
