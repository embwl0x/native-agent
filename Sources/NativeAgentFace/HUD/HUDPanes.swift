// Blueprint: | `HUDPanes.swift` | The HUD pane views: presence card with its places dropdown (the card's tap, named Places to accessibility) and, as Simple's card does, the newest question waiting on the user on its line, which opens that question's own detail, view switch, chat with its conversation menu and fold (an approval waiting on the user takes the menu's place), the orb with its waiting dot, the page, the Work pane (a thing looked at, shown only for the open conversation and closed when the conversation changes, Make or Sense), and each of the agent's pane windows (a live pane, whose Close is its own Close lever's tap and the control `pane close` names, its strip below leaving title and Close to the bar, or the page it was kept as, whose Close hides it; a live pane whose shown presentation turns leaving is closed through that same Close unless the user has hold of it, each try bound to the presentation revision that turned leaving, so a replacement ends it; a live pane tells the controller the presentation its slot publishes, the one identity that settles the waits of every presentation it displaced, and its drawing: its natural glass height, its bar and its body's, measured for the presentation revision it shows, and the width it measured at, so the window can be as tall as its drawing and a show can answer once that revision has settled), a live pane's glass its own look over the HUD's when its presentation carries one (held through its leaving and handed on at Keep), a kept page's the look it was kept with, under one title bar with the grip and a worded Close (`HUDPaneBar`, on the 4-point grid: 12 above, 8 below and between, its title a header in the glass's named secondary ink on the pane's one 20-point inset and Close's word on the same inset from the right, which the pane's drawn capture wears too) |

import NativeAgentShared
import SwiftUI

struct HUDPresencePane: View {
    var body: some View {
        let hud = HUDController.shared
        let open = hud.placesOpen
        let up = hud.growsUp.contains(.presence)
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if open, up { dropdown }
            SimpleAgentCard(selected: false, chat: { hud.togglePlaces() }, asks: true, places: true)
            .frame(width: SimpleSidebar.width)
            .contentShape(Rectangle())
            .ownControl(.places)
            .hudGrip()
            if open, !up { dropdown }
        }
        .environment(\.layoutProfile, SimpleViewMode.simple)
        .faceObservation(.key(.layout))
        .faceObservation(.key(.contacts))
        .faceObservation(.key(.helpers))
    }

    private var selectedPlace: ShellSurface? {
        let hud = HUDController.shared
        if case .place(let row)? = hud.page { return row.surface }
        return hud.page == nil && !hud.chatFolded ? .chat : nil
    }

    private var dropdown: some View {
        let hud = HUDController.shared
        let locked = HUDMotion.locked
        return VStack(alignment: .leading, spacing: 6) {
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
                hud.closePlaces()
            }
            Divider()
            Button(locked ? "Unlock layout" : "Lock layout", systemImage: locked ? "lock.open" : "lock") {
                hud.closePlaces()
                hud.toggleLock()
            }
            .buttonStyle(.shellPlain)
            .font(ShellType.label)
            .padding(.vertical, NativeAgentSpacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .padding(NativeAgentSpacing.md)
        .frame(width: SimpleSidebar.width, alignment: .leading)
        .hudGlass(in: RoundedRectangle(cornerRadius: SimpleAgentCard.radius, style: .continuous))
    }
}

struct HUDViewsPane: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.grid.2x3.fill")
                .font(ShellType.glyph)
                .foregroundStyle(NativeAgentShell.secondary)
                .frame(width: 14, height: NativeAgentShellLayout.controlHeight)
                .contentShape(Rectangle())
                .help("Drag to move")
                .accessibilityHidden(true)
            ViewModeSwitch()
        }
        .padding(.leading, NativeAgentSpacing.sm)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .contentShape(Capsule())
        .hudGrip()
        .hudGlass(in: Capsule())
    }
}

struct HUDChatPane: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let session = appModel.activeChatSessionId
        VStack(spacing: 0) {
            HUDChatBar(sessionId: session)
            if session.isEmpty {
                NativeEmptyState(title: "No conversation is open.", detail: "",
                                 action: ShellStateAction(title: "New chat", own: .newChat) { Task { await appModel.newChatSession() } })
            } else {
                DetachedChatPanelView(sessionId: session).id(session)
            }
        }
        .hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous))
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
                .foregroundStyle(.secondary)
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
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let mark = appModel.agentMarkState(for: appModel.activeChatSessionId)
        let deskWaiting = appModel.waitingOnPerson == true
        let waiting = deskWaiting || mark == .waitingOnYou
        FacePreferences(keys: [HazeColor.key]) {
            Button { HUDController.shared.unfold(focus: true) } label: {
                AgentMarkAlive(state: mark)
                    .frame(width: 52, height: 52)
                    .frame(width: 64, height: 64)
                    .overlay(alignment: .topTrailing) {
                        if deskWaiting && mark != .waitingOnYou {
                            Circle().fill(NativeAgentShell.needsYou).frame(width: 7, height: 7).padding(14)
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(waiting ? "Waiting on you. Unfold the chat" : "Unfold the chat")
            .accessibilityLabel(waiting ? "Unfold chat. Waiting on you" : "Unfold chat")
        }
        .frame(width: 64, height: 64)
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
        guard case .place(let row)? = page else { return "" }
        return row.surface?.title(agentName: appModel.agentDisplayName, simple: true) ?? ""
    }

    private func back() {
        HUDController.shared.closePage()
        HUDController.shared.showChat(focus: true)
    }
}

struct HUDOwnPane: View {
    let key: String
    @Environment(AppModel.self) private var appModel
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
                    ConversationPaneView(page: key, barred: true, touched: { hud.hold(key) }, ended: { kept in
                        let glass = look
                        Task { @MainActor in HUDController.shared.paneEnded(key, kept: kept, glass: glass) }
                    }, undrawn: { hud.undrawn(key, why: $0) })
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .onChange(of: kept == nil ? snapshot?.version : nil, initial: true) { _, now in hud.presented(key, now) }
        .onChange(of: kept == nil && snapshot?.leaving == true ? snapshot?.version : nil) { _, leaving in
            if let leaving, hud.letsGo(key) { retire(leaving: leaving, tries: 2) }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { wide = $0 }
        .onPreferenceChange(ConversationPaneView.Natural.self) { natural = $0 }
        .onChange(of: Self.drawing(head: head, body: natural, width: wide)) { _, drawing in
            if let drawing { hud.hug(key, drawing) }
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
            if outcome.failure != nil, tries > 1, HUDController.shared.letsGo(key) { retire(leaving: version, tries: tries - 1) }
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
                        ShellLoadingState(text: "Waiting…").padding(NativeAgentShellLayout.plateInsets)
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

private struct HUDIssueLine: View {
    let text: String

    var body: some View {
        Text(text).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            .hudStatusWell()
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, HUDPaneBar.inset)
    }
}

struct HUDPaneBar: View {
    static let inset = NativeAgentSpacing.pageInset
    let title: String
    let closeLabel: String
    var own: OwnControlName? = nil
    let close: @MainActor () -> Void
    @Environment(\.faceSecondaryInk) private var quiet

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Text(title)
                .font(ShellType.labelSemibold)
                .foregroundStyle(quiet.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: NativeAgentSpacing.xs)
            Button("Close") { close() }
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
