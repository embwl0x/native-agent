// Blueprint: | `HUDPanes.swift` | The HUD pane views: presence card with its places unfolding out of it as one surface (the card's own carried by it; the card's tap, named Places to accessibility with whether they are open, its accessibility escape folding them and accessibility focus returned to it when kept places fold; Lock layout a row on the shared row button, with a line under it while the saved layout cannot be read; the place marked the one the page pane shows, a peek's before the kept page; Agents and Helpers unfolding and folding inside it, `HUDPlacesFold`: their rows measured, the card's window held while the fold's height and words are driven from their live values on the animator and glide the places' unfold uses, a change mid-glide retargeting from where it is, a cross-fade under Reduce Motion; the surface's frame and card reported for the places' hold and click routing) and, as Simple's card does, the newest question waiting on the user on its line, which opens that question's own detail, view switch, chat with a reading position per conversation (the one reader of a message reveal while unfolded, its composer seen as hidden while folded), the app's notices over it, the restore failure with its retry when no conversation is open, its conversation menu and fold (an approval waiting on the user takes the menu's place), the orb with its waiting dot, the page (its bar naming the place, or the agent's or helper's thread), the Work pane (a thing looked at, shown only for the open conversation and closed when the conversation changes, Make or Sense), the command palette (the shell's one `CommandPaletteView` on one pane glass, its letting itself go closing the pane), and each of the agent's pane windows (a live pane, whose Close is its own Close lever's tap and the control `pane close` names, its strip below leaving title and Close to the bar, or the page it was kept as, whose Close hides it; a live pane whose shown presentation turns leaving is closed through that same Close unless the user has hold of it, each try bound to the presentation revision that turned leaving, so a replacement ends it; a live pane tells the controller, as the window it draws in, the presentation its slot publishes, the one identity that settles the waits of every presentation it displaced, and its drawing: its natural glass height, its bar and its body's, measured for the presentation revision it shows, and the width it measured at, so the window can be as tall as its drawing and a show can answer once that revision has settled), a live pane's glass its own look over the HUD's when its presentation carries one (held through its leaving and handed on at Keep), a kept page's the look it was kept with, under one title bar with the grip and a worded Close (`HUDPaneBar`, on the 4-point grid: 12 above, 8 below and between, its title a header in the glass's named secondary ink on the pane's one 20-point inset and Close's word on the same inset from the right, which the pane's drawn capture wears too); the page, the chat and each of the agent's panes stage a destination they open in place on the stage the controller keeps for that pane (`PageSheetStage.hud()`: the destination takes the pane under that same bar, worded Done, its title wrapping whole) |

import NativeAgentShared
import SwiftUI

struct HUDPresencePane: View {
    @State private var card: CGFloat = 0
    @AccessibilityFocusState private var opener: Bool

    var body: some View {
        let hud = HUDController.shared
        let shown = hud.placesShown
        let up = hud.growsUp.contains(.presence)
        VStack(alignment: .leading, spacing: 0) {
            if shown, up { dropdown(up: true) }
            SimpleAgentCard(selected: false, chat: { hud.togglePlaces() }, asks: true, places: true, placesOpen: hud.placesOpen)
            .environment(\.hudCarried, true)
            .accessibilityFocused($opener)
            .accessibilityAction(.escape) { if hud.placesOpen { hud.closePlaces() } }
            .frame(width: SimpleSidebar.width)
            .contentShape(Rectangle())
            .ownControl(.places)
            .hudGrip()
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { card = $0; hud.placesCard = $0 }
            if shown, !up { dropdown(up: false) }
        }
        .frame(width: SimpleSidebar.width)
        .modifier(HUDUnfolding(shown: shown, up: up, card: card))
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(HUDGlass.space)) }) { hud.placesFrame = $0 }
        .frame(height: shown ? hud.placesHeld : nil, alignment: up ? .bottom : .top)
        .onChange(of: hud.placesKept) { was, now in if was, !now, !hud.paletteOpen { opener = true } }
        .environment(\.layoutProfile, SimpleViewMode.simple)
        .faceObservation(.key(.layout))
        .faceObservation(.key(.contacts))
        .faceObservation(.key(.helpers))
    }

    private var selectedPlace: ShellSurface? {
        let hud = HUDController.shared
        let page = hud.peek ?? hud.page
        if case .place(let row)? = page { return row.surface }
        return page == nil && !hud.chatFolded ? .chat : nil
    }

    private func dropdown(up: Bool) -> some View {
        let hud = HUDController.shared
        let locked = HUDMotion.locked
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            SimplePlaces(selectedPlace: selectedPlace, open: { pane in
                switch pane {
                case .agent: hud.showChat(focus: true)
                case .contact(let id): hud.open(.contact(id))
                case .helper(let id): hud.open(.helper(id))
                }
                hud.closePlaces()
            }, peek: { surface, pages in
                hud.peekPlace(surface, pages: pages)
            }) { surface, pages in
                hud.choose(surface, pages: pages)
                if surface == .chat { hud.closePlaces() }
            }
            Button {
                hud.closePlaces()
                hud.toggleLock()
            } label: {
                Text(locked ? "Unlock layout" : "Lock layout").shellRowLabel().frame(minHeight: NativeAgentShellLayout.controlHeight)
            }
            .buttonStyle(.shellRow)
            .font(ShellType.label)
            .padding(.top, NativeAgentSpacing.sm)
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
            if mounted {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) { content }
                    .padding(.top, NativeAgentSpacing.xs)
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
        guard !reduceMotion, let presence = hud.panels[.presence], presence.isVisible else { return fade(to: goal) }
        hud.holdPlaces(key, growing: max(goal.height - height, 0))
        let from = (height: height, seen: seen)
        let animator = HUDPresenceAnimator(on: presence, from: 0, to: 1, apply: { step in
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

struct HUDViewsPane: View {

    var body: some View {
        ViewModeSwitch()
            .padding(.leading, NativeAgentSpacing.sm + NativeAgentSpacing.md + NativeAgentSpacing.xs)
            .padding(.trailing, NativeAgentSpacing.xs)
            .padding(.vertical, NativeAgentSpacing.sm)
            .overlay(alignment: .leading) {
                Image(systemName: "circle.grid.3x3.fill")
                    .font(ShellType.glyph)
                    .foregroundStyle(ShellInk.quiet)
                    .frame(width: NativeAgentSpacing.md)
                    .frame(maxHeight: .infinity)
                    .padding(.leading, NativeAgentSpacing.sm)
                    .contentShape(Rectangle())
                    .help("Drag to move")
                    .accessibilityHidden(true)
            }
            .contentShape(Capsule())
        .hudGrip()
        .hudGlass(in: Capsule())
    }
}

struct HUDChatPane: View {
    @Environment(AppModel.self) private var appModel
    @State private var transcriptHandle = TranscriptDocumentHandle()

    var body: some View {
        let session = appModel.activeChatSessionId
        let folded = HUDController.shared.chatFolded
        VStack(spacing: 0) {
            HUDChatBar(sessionId: session)
            ZStack(alignment: .top) {
                if session.isEmpty, let issue = appModel.chatRestoreIssue {
                    ChatRestoreIssueState(issue: issue)
                } else if session.isEmpty {
                    NativeEmptyState(title: "No conversation is open.", detail: "",
                                     action: ShellStateAction(title: "New chat", own: .newChat) { Task { await appModel.newChatSession() } })
                } else {
                    DetachedChatPanelView(sessionId: session, transcriptHandle: transcriptHandle).id(session)
                }
                NoticeLane(centers: [appModel.systemToasts], kinds: [.error, .warn])
                    .padding(.top, NativeAgentSpacing.xs)
            }
        }
        .stagesSheets(HUDController.shared.sheets(.chat))
        .faceStage(\.chatStage, shown: !folded)
        .hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous))
        .onChange(of: folded ? nil : appModel.pendingChatReveal, initial: true) { _, asked in
            guard let asked else { return }
            appModel.pendingChatReveal = nil
            transcriptHandle.reveal(asked)
        }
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
        HStack(spacing: NativeAgentShellLayout.plateGap) {
            ZStack(alignment: .leading) {
                HUDConversationMenu(sessionId: sessionId)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(approval == nil ? 1 : 0)
                    .allowsHitTesting(approval == nil)
                    .disabled(approval != nil)
                    .accessibilityHidden(approval != nil)
                HStack(spacing: NativeAgentShellLayout.plateGap) {
                    TurnStepLine(sessionId: sessionId, line: approval ?? "", animates: approval != nil)
                }
                .opacity(approval == nil ? 0 : 1)
                .allowsHitTesting(approval != nil)
                .accessibilityHidden(approval == nil)
            }
            .animation(NativeAgentMotion.crossfade, value: approval == nil)
            Button("Fold") { HUDController.shared.fold() }
                .buttonStyle(.shellPlain)
                .font(ShellType.label)
                .help("Fold to the orb")
                .accessibilityLabel("Fold chat")
                .ownControl(.fold)
        }
        .padding(NativeAgentShellLayout.plateInsets)
        .contentShape(Rectangle())
        .hudGrip()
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
            ForEach(rows.filter { !empty.contains($0) || $0 == sessionId }, id: \.self) { id in
                if let name = title(id) {
                    Button(name) { Task { await appModel.selectChatSession(id: id) } }
                        .disabled(id == sessionId)
                }
            }
        } label: {
            Text(title(sessionId) ?? appModel.agentDisplayName)
                .font(ShellType.labelSemibold)
                .foregroundStyle(ShellInk.quiet)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Switch conversation")
    }

    private func title(_ id: String) -> String? {
        appModel.face.slot(.session(id)).select("hud.menuTitle", as: SessionRowFace.self) { row in row.flatMap { $0.isPresent ? $0.title : nil } }
    }
}

struct HUDOrbPane: View {
    static let size = NativeAgentShellLayout.orbSize
    static let mark = NativeAgentShellLayout.orbMarkSize
    static let dotInset: CGFloat = 14
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let needsYou = appModel.agentActivity(for: appModel.activeChatSessionId).kind == .needsYou
        let deskWaiting = appModel.waitingOnPerson == true
        let waiting = deskWaiting || needsYou
        FacePreferences(keys: [HazeColor.key]) {
            Button { HUDController.shared.unfold(focus: true) } label: {
                AgentMarkAlive()
                    .frame(width: Self.mark, height: Self.mark)
                    .frame(width: Self.size, height: Self.size)
                    .overlay(alignment: .topTrailing) {
                        if deskWaiting && !needsYou {
                            NeedsYouDot().padding(Self.dotInset)
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(waiting ? "I'm waiting on you. Unfold the chat" : "Unfold the chat")
            .accessibilityLabel(waiting ? "Unfold chat. I'm waiting on you" : "Unfold chat")
        }
        .frame(width: Self.size, height: Self.size)
        .hudGlass(in: Circle())
        .hudGrip()
    }
}

struct HUDPagePane: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let hud = HUDController.shared
        let page = hud.shown
        VStack(spacing: 0) {
            HUDPaneBar(title: title(page), closeLabel: "Close page") { hud.closePage() }
            Group {
                switch page {
                case .place(let row)?: ShellPlacePage(shown: row) { hud.choose($0) }
                case .contact(let id)?: SimpleContactThread(contactID: id) { back() }.id(id)
                case .helper(let id)?: SimpleHelperRuns(helperID: id) { back() }.id(id)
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
        .task(id: page) {
            if case .place(.item(let item))? = page { await appModel.refreshPlace(item) }
        }
    }

    private func title(_ page: HUDPage?) -> String {
        switch page {
        case .place(let row)?: row.surface?.title(agentName: appModel.agentDisplayName, simple: true) ?? ""
        case .contact(let id)?:
            appModel.face.slot(.contacts).select("label." + id, as: ContactsFace.self) { $0?.contacts.first { $0.id == id }?.label } ?? id
        case .helper(let id)?:
            appModel.face.slot(.helpers).select("name." + id, as: HelpersFace.self) { $0?.rows.first { $0.id == id }?.title } ?? id
        case nil: ""
        }
    }

    private func back() {
        HUDController.shared.closePage()
        HUDController.shared.showChat(focus: true)
    }
}

struct HUDOwnPane: View {
    let key: String
    @Environment(AppModel.self) private var appModel
    @Environment(\.hudFeel) private var feel
    @State private var issue: String?
    @State private var head: ConversationPaneView.Measure?
    @State private var natural: ConversationPaneView.Measure?
    @State private var wide: CGFloat = 0
    @State private var look: GlassLook?

    var body: some View {
        let hud = HUDController.shared
        let kept = key.hasPrefix(HUDController.keptPrefix) ? String(key.dropFirst(HUDController.keptPrefix.count)) : nil
        let snapshot = appModel.face.slot(.page(kept ?? key)).value(as: PartFaceSnapshot.self)
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HUDPaneBar(title: snapshot?.face?.title ?? kept ?? "Pane",
                           closeLabel: "Close pane", own: kept == nil ? .paneClose : nil) { kept == nil ? retire() : hud.hidePane(key) }
                if let issue { HUDIssueLine(text: issue) }
            }
            .background { ConversationPaneView.probe(snapshot?.version) { head = $0 } }
            Group {
                if let kept {
                    ShellPlacePage(shown: .page(kept)) { hud.choose($0) }
                } else {
                    ConversationPaneView(page: key, barred: true, touched: { hud.hold(key, from: feel) }, ended: { kept in
                        let glass = look, ending = feel
                        Task { @MainActor in HUDController.shared.paneEnded(key, kept: kept, glass: glass, from: ending) }
                    }, undrawn: { hud.undrawn(key, why: $0, from: feel) })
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
        .onChange(of: kept == nil ? snapshot?.version : nil, initial: true) { _, now in hud.presented(key, now, from: feel) }
        .onChange(of: kept == nil && snapshot?.leaving == true ? snapshot?.version : nil) { _, leaving in
            if let leaving, hud.letsGo(key, from: feel) { retire(leaving: leaving, tries: 2) }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { wide = $0 }
        .onPreferenceChange(ConversationPaneView.Natural.self) { natural = $0 }
        .onChange(of: Self.drawing(head: head, body: natural, width: wide)) { _, drawing in
            if let drawing { hud.hug(key, drawing, from: feel) }
        }
    }

    static func drawing(head: ConversationPaneView.Measure?, body: ConversationPaneView.Measure?, width: CGFloat) -> HUDPanel.Drawing? {
        guard let head, let body, head.revision == body.revision else { return nil }
        return HUDPanel.Drawing(glass: head.height + body.height, revision: body.revision, width: width)
    }

    private func retire(leaving version: String? = nil, tries: Int = 0) {
        let snapshot = appModel.face.slot(.page(key)).value(as: PartFaceSnapshot.self)
        if let version, snapshot?.version != version || snapshot?.leaving != true { return }
        let rows = snapshot?.drawnLevers.flatMap(\.allRows) ?? []
        guard let row = rows.first(where: { $0.actions?.contains { $0.id == "pane.close" } == true }),
              let call = row.actions?.first(where: { $0.id == "pane.close" })?.call else { return HUDController.shared.hidePane(key) }
        issue = nil
        let submission = FaceActSubmission(id: UUID(), row: row.id, action: "pane.close", value: nil, expectedCall: call,
                                           expectedPageRevision: row.pageRevision)
        Task {
            let outcome = await appModel.pageDoor(page: key, open: { _ in }).act(submission)
            guard tries > 0 else { return issue = outcome.failure.map { FaceActionFeedback.message($0, action: "close the pane") } }
            if outcome.failure != nil, tries > 1, HUDController.shared.letsGo(key, from: feel) { retire(leaving: version, tries: tries - 1) }
        }
    }
}

struct HUDWorkPane: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var readIssue: String?

    var body: some View {
        let hud = HUDController.shared
        let title = switch hud.work {
        case .make?: "Make"
        case .sense?: "Sense"
        default: "Look"
        }
        VStack(spacing: 0) {
            HUDPaneBar(title: title, closeLabel: "Close " + title) { hud.closeWork() }
            if let readIssue { HUDIssueLine(text: readIssue) }
            Group {
                switch hud.work {
                case .make(let ref)?: WorkPaneMakeView(ref: ref)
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
        CommandPaletteView(isPresented: Binding(get: { hud.paletteOpen }, set: { if !$0 { hud.closePalette() } }))
            .hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous))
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

struct HUDPaneBar: View {
    static let inset = NativeAgentSpacing.pageInset
    let title: String
    var word = "Close"
    let closeLabel: String
    var own: OwnControlName? = nil
    var wraps = false
    let close: @MainActor () -> Void

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Text(title)
                .font(ShellType.labelSemibold)
                .foregroundStyle(ShellInk.quiet)
                .lineLimit(wraps ? nil : 1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: NativeAgentSpacing.xs)
            Button(word) { close() }
                .buttonStyle(.shellPlain)
                .font(ShellType.label)
                .accessibilityLabel(closeLabel)
                .ownControl(own)
        }
        .padding(EdgeInsets(top: NativeAgentSpacing.md, leading: Self.inset, bottom: NativeAgentSpacing.sm,
                            trailing: Self.inset - ShellPlainButtonStyle.wordPad))
        .contentShape(Rectangle())
        .hudGrip()
    }
}

extension PageSheetStage {
    static func hud() -> PageSheetStage {
        PageSheetStage { title, done in
            AnyView(HUDPaneBar(title: title ?? "", word: "Done", closeLabel: "Done", wraps: true, close: done))
        }
    }
}
