import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatComposerSettings.swift` | Native composer menus, context receipt and view-held control requests with checked feedback; its Mac-control and conversation observations and settings refresh run only while its window is seen (ordered in and not occluded), its menu anchors and its registration as the composer `QuietSelfAdmin` serves only while its window is ordered in, and an admitted control request keeps its lifetime |

enum ChatComposerCard: String, Hashable, CaseIterable {
    case model, effort = "think", trust, context
}

struct ComposerSessionRefresh: ViewModifier {
    let sessionID: String
    var live = true

    func body(content: Content) -> some View {
        content.modifier(FaceObservation(demand: live && !sessionID.isEmpty ? .composer(session: sessionID) : nil))
    }
}

struct ChatComposerSettings: View {
    @Environment(AppModel.self) var appModel
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }
    @State private var windowPresence = WindowPresence()
    #if DEBUG
    @State private var capturedCard = false
    #endif
    private var live: Bool { chatPageIsVisible && windowPresence.ordered && !quietOffscreenRead }
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(ComposerShellState.self) var cardState: ComposerShellState?

    private var routing: QuietComposerCommands.Routing { .init(appModel: appModel) }

    private struct ControlScope: Hashable {
        let session: String
        let live: Bool
    }
    private struct ControlTask: Hashable {
        let scope: ControlScope
        let request: UUID?
    }
    private var controlScope: ControlScope {
        .init(session: appModel.activeChatSessionId, live: chatPageIsVisible && !quietOffscreenRead)
    }

    var focusWordToken: Int
    private var handoffWouldChange: Bool {
        appModel.face.slot(.macControl).select("handoffWouldChange", as: MacControlFace.self) { $0?.handoffWouldChange == true }
    }
    private var handoffProblem: String? {
        appModel.face.slot(.macControl).select("handoffProblem", as: MacControlFace.self) {
            if case .unavailable(let failure)? = $0?.state { return failure.localizedDescription }
            return nil
        }
    }
    @FacePreference(ShotgunController.enabledKey) private var shotgunEnabled = true
    @Environment(\.hudSurfaced) private var hudSurfaced

    @FocusState private var focusedWord: ChatComposerCard?

    init(focusWordToken: Int = 0) {
        self.focusWordToken = focusWordToken
    }

    private static let ring: [ChatComposerCard] = [.context, .model, .effort, .trust]

    var body: some View {
        let scope = controlScope
        let request = cardState?.controlCommands.first
        let issue = cardState?.controlIssues.first
        FacePreferences(keys: [ShotgunController.enabledKey]) { preferenceContent }
            .background { AgentMarkWindowWatch { windowPresence = $0 } }
            .task(id: ControlTask(scope: scope, request: request?.id)) {
                guard scope.live, !Task.isCancelled, let request, let cardState,
                      request.session == scope.session, cardState.controlCommands.contains(where: { $0.id == request.id }) else { return }
                defer { cardState.controlCommands.removeAll { $0.id == request.id } }
                do { try await request.perform(appModel) }
                catch {
                    guard !Task.isCancelled, appModel.activeChatSessionId == request.session,
                          cardState.controlCommands.contains(where: { $0.id == request.id }) else { return }
                    cardState.controlIssues.append(.init(id: request.id,
                        message: FaceActionFeedback.message(error, action: request.operation.words)))
                }
            }
            .onChange(of: scope) { _, _ in
                if !quietOffscreenRead { cardState?.endControls() }
            }
            .onChange(of: windowPresence.ordered, initial: true) { _, ordered in
                guard !quietOffscreenRead, let cardState else { return }
                if ordered { QuietSelfAdmin.shared.attach(cards: cardState) } else { QuietSelfAdmin.shared.detachComposer(cards: cardState) }
            }
            #if DEBUG
            .onChange(of: live, initial: true) { _, live in
                guard live, !capturedCard, let cardState, let card = composerCardRequestedForCapture() else { return }
                capturedCard = true
                DispatchQueue.main.async { cardState.open(card) }
            }
            #endif
            .onDisappear {
                guard !quietOffscreenRead else { return }
                cardState?.endControls()
                if let cardState { QuietSelfAdmin.shared.detachComposer(cards: cardState) }
            }
            .alert("Chat control could not be changed", isPresented: Binding(
                get: { issue != nil },
                set: { if !$0, let issue { cardState?.controlIssues.removeAll { $0.id == issue.id } } }
            )) {
                Button("OK") {
                    if let issue { cardState?.controlIssues.removeAll { $0.id == issue.id } }
                }
            } message: {
                Text(issue?.message ?? "")
            }
    }

    private var preferenceContent: some View {
        let confirmationSession = cardState?.fullMacConfirmationSession
        return HStack(spacing: 0) {
            if let handoffProblem {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(ShellInk.trouble)
                    .help(handoffProblem)
                    .accessibilityLabel(handoffProblem)
                    .padding(.trailing, NativeAgentSpacing.md)
            }
            if handoffWouldChange {
                Button("Let \(appModel.agentDisplayName) use the Mac") {
                    guard NativePersonInput.currentActivation else { return }
                    guard let generation = appModel.face.slot(.macControl).value(as: MacControlFace.self)?.handoffGeneration else {
                        cardState?.controlIssues.append(.init(id: UUID(), message: "Mac control has no confirmed hand-back generation."))
                        return
                    }
                    enqueue(.handBack(generation))
                }
                .buttonStyle(.shellPlain)
                .font(ShellType.label)
                .padding(.trailing, NativeAgentSpacing.md)
                .help("Your mouse or keyboard took the Mac back. Control stays yours until you hand it back here.")
            }
            if !hudSurfaced {
                ViewThatFits(in: .horizontal) {
                    HeldControlSize { Toggle("Shotgun", isOn: $shotgunEnabled).fixedSize() }
                    HeldControlSize { Toggle("Shotgun", isOn: $shotgunEnabled).labelsHidden() }
                }
                .layoutPriority(-1)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(FaceSwitchTint.on)
                .font(ShellType.label)
                .foregroundStyle(ShellInk.quiet)
                .help("""
                    On: when I start driving the Mac, this window steps aside into Shotgun, a small chat you can keep typing in. Off: I work in the \
                    background and this window stays put. Its shortcut (Settings) or View ▸ Show Shotgun shows it either way.
                    """)
                .accessibilityIdentifier("chat.composer.shotgun")
            }
            Spacer(minLength: 0)

            if routing.fastIsOn {
                Button {
                    guard let presentation = routing.presentation else { return }
                    if presentation.contract != nil {
                        SettingsLink.open(.bots)
                        return
                    }
                    enqueue(.fast(false))
                } label: {
                    Text("Fast")
                        .font(ShellType.label)
                        .foregroundStyle(ShellInk.text)
                }
                .buttonStyle(.shellPlain)
                .background(NativeAgentShell.softFill, in: RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous))
                .padding(.trailing, NativeAgentSpacing.md)
                .help(routing.isBotConversation ? "Fast is on for this helper. Tell me in chat to change it." : "Fast is on. Click to turn it off.")
                .accessibilityIdentifier("chat.composer.fast")
                .accessibilityLabel("Fast is on")
                .accessibilityHint(routing.isBotConversation ? "Opens Helpers" : "Turns Fast off")
            }

            contextRing
            .ownControl(.context)

            separator

            modelMenuWord
            .ownControl(.model)
            .layoutPriority(1)

            separator

            if routing.isBotConversation {
                word(
                    .effort,
                    text: routing.effortWord,
                    help: "This conversation uses its helper's thinking level. Tell me in chat to change it.",
                    accessibility: "Helper thinking: \(routing.effortWord). Tell me in chat to change it",
                    identifier: "chat.composer.effort"
                )
                .ownControl(.thinking)
                .layoutPriority(2)
            } else {
                nativeMenuWord(.effort, text: routing.effortWord,
                               help: "How much thinking I spend on a turn.",
                               identifier: "chat.composer.effort")
                .ownControl(.thinking)
                .layoutPriority(2)
            }

            separator

            nativeMenuWord(.trust, text: routing.trustWord,
                           help: "Your saved permissions, used throughout the app.",
                           identifier: "chat.composer.trust")
            .ownControl(.trust)
            .layoutPriority(2)

        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .font(ShellType.label)

        .liveTask(id: windowPresence.seen) { [seen = windowPresence.seen] in
            if seen { await appModel.refreshChatFace(.settings) }
        }
        .modifier(FaceObservation(demand: windowPresence.seen ? .key(.macControl) : nil))
        .modifier(ComposerSessionRefresh(sessionID: appModel.activeChatSessionId, live: chatPageIsVisible && windowPresence.seen))
        .onChange(of: focusWordToken) { _, _ in focusedWord = .model }
        .alert("Enable Full Mac access?", isPresented: Binding(
            get: { confirmationSession != nil },
            set: { if !$0 { cardState?.fullMacConfirmationSession = nil } }
        )) {
            Button("Enable Full Mac", role: .destructive) {
                guard controlScope.live, let confirmationSession, confirmationSession == appModel.activeChatSessionId else { return }
                cardState?.applyTrust(.fullMac, session: confirmationSession, confirmed: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
                I can read and change files anywhere, run commands, control your Mac, and move files or put them in the Trash. I can act on my own, and \
                files are backed up before changes. macOS privacy permissions still apply. This stays active until you change Trust.
                """)
        }
    }

    private func enqueue(_ operation: ComposerControlCommand.Operation, session: String? = nil) {
        let session = session ?? appModel.activeChatSessionId
        guard controlScope.live, session == appModel.activeChatSessionId else { return }
        cardState?.enqueueControl(operation, session: session)
    }

    private var widestEffortWordWidth: CGFloat? {
        routing.efforts.map { wordWidth($0.label) }.max()
    }

    private func wordWidth(_ text: String) -> CGFloat {
        let font = ShellType.appKit(ShellType.labelSize, weight: .medium)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private func isActive(_ card: ChatComposerCard) -> Bool {
        cardState?.activePane == card
    }

    private var separator: some View {
        Text("·")
            .font(ShellType.label)
            .foregroundStyle(ShellInk.quiet)
            .padding(.horizontal, NativeAgentSpacing.xs)
            .fixedSize()
            .accessibilityHidden(true)
    }

    private var contextRing: some View {
        Button {
            toggleContextPopover()
        } label: {
            ComposerContextRing(sessionId: appModel.activeChatSessionId)
        }
        .buttonStyle(.shellPlain)
        .background {
            if isActive(.context) {
                RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous)
                    .fill(NativeAgentShell.softFill)
            }
        }
        .buttonFocusable()
        .focused($focusedWord, equals: .context)
        .background(ComposerMenuAnchor(card: .context, state: cardState,
                                      live: live,
                                      build: { NSMenu() }))
        .accessibilityIdentifier("chat.composer.context")
        .popover(isPresented: Binding(
            get: { cardState?.activePane == .context },
            set: { if !$0, cardState?.activePane == .context { cardState?.dismiss() } }
        ), arrowEdge: .top) {
            if let state = cardState {
                ComposerContextReceiptCard(sessionId: appModel.activeChatSessionId, shell: state)
                    .padding(NativeAgentSpacing.md)
                    .frame(width: NativeAgentShellLayout.popoverWidth + NativeAgentSpacing.md * 2)
            }
        }
        .accessibilityHint(isActive(.context)
            ? "Closes the context receipt"
            : "Opens the context receipt for the last turn")
        .onKeyPress(.space) { toggleContextPopover(); return .handled }
        .onKeyPress(.return) { toggleContextPopover(); return .handled }
        .onKeyPress(.escape) {
            guard isActive(.context) else { return .ignored }
            cardState?.dismiss()
            return .handled
        }
        .onKeyPress(keys: [.tab, .backTab]) { press in tab(.context, press) }
    }

    private func toggleContextPopover() {
        if isActive(.context) { cardState?.dismiss() }
        else { cardState?.open(.context) }
    }

    private func tab(_ card: ChatComposerCard, _ press: KeyPress) -> KeyPress.Result {
        let ring = ChatComposerSettings.ring
        guard let index = ring.firstIndex(of: card) else { return .ignored }
        let next = index + (press.modifiers.contains(.shift) ? -1 : 1)
        guard ring.indices.contains(next) else { return .ignored }
        cardState?.dismiss()
        focusedWord = ring[next]
        return .handled
    }

    @ViewBuilder
    private var modelMenuWord: some View {
        if routing.isBotConversation {
            word(
                .model,
                text: routing.modelWord,
                help: "This conversation uses its helper's model. Tell me in chat to change it.",
                accessibility: "Helper model. Tell me in chat to change it",
                identifier: "chat.composer.model"
            )
        } else {
            nativeMenuWord(.model, text: routing.modelWord,
                           help: "\(appModel.displayedChatProvider) · \(appModel.displayedChatModel). Choose the model for Chat.",
                           identifier: "chat.composer.model")
        }
    }

    private func menuWordLabel(_ text: String, minWidth: CGFloat? = nil, shortens: Bool = false) -> some View {
        let tail = shortens ? text.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) : nil
        return ViewThatFits(in: .horizontal) {
            Text(text).fixedSize()
            if let tail { Text(tail).fixedSize() }
            Text(text).truncationMode(.middle)
        }
            .font(ShellType.labelMedium)
            .lineLimit(1)
            .frame(minWidth: minWidth)
    }

    private func word(
        _ card: ChatComposerCard, text: String, help: String,
        accessibility: String, identifier: String
    ) -> some View {
        Button {
            SettingsLink.open(.bots)
        } label: {
            menuWordLabel(text, minWidth: card == .effort ? widestEffortWordWidth : nil, shortens: card == .model)
        }
        .buttonStyle(.shellPlain)
        .buttonFocusable()
        .focused($focusedWord, equals: card)
        .help(help)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(accessibility)
        .onKeyPress(keys: [.tab, .backTab]) { tab(card, $0) }
    }

    private func nativeMenuWord(_ card: ChatComposerCard, text: String,
                                help: String, identifier: String) -> some View {
        Button { cardState?.open(card) } label: {
            menuWordLabel(text, minWidth: card == .effort ? widestEffortWordWidth : nil, shortens: card == .model)
        }
        .disabled(card != .trust && routing.residentPresentation == nil)
        .buttonStyle(.shellPlain)
        .buttonFocusable()
        .focused($focusedWord, equals: card)
        .background(ComposerMenuAnchor(card: card, state: cardState,
                                      live: live,
                                      build: { makeMenu(card) }))
        .help(help)
        .accessibilityIdentifier(identifier)
        .accessibilityHint("Opens a menu")
        .onKeyPress(.space) { cardState?.open(card); return .handled }
        .onKeyPress(.return) { cardState?.open(card); return .handled }
        .onKeyPress(keys: [.tab, .backTab]) { tab(card, $0) }
    }

    private func makeMenu(_ card: ChatComposerCard) -> NSMenu {
        let routing = self.routing
        let menu = NSMenu()
        menu.autoenablesItems = false
        if card != .trust && routing.residentPresentation == nil { return menu }
        switch card {
        case .model:
            for group in routing.providerGroups {
                let providers = NSMenu()
                providers.autoenablesItems = false
                if let vendors = group.vendorGroups {
                    for vendor in vendors {
                        let models = NSMenu()
                        models.autoenablesItems = false
                        addModels(vendor.models, provider: group.id, to: models)
                        addSubmenu(vendor.provider, submenu: models, to: providers)
                    }
                } else { addModels(group.models, provider: group.id, to: providers) }
                addSubmenu(group.provider, submenu: providers, to: menu,
                           selected: group.id == appModel.displayedChatProvider)
            }
            menu.addItem(.separator())
            if routing.selectedModelSupportsFast {
                menu.addItem(composerMenuItem("fast", "Fast", selected: routing.fastIsOn) {
                    guard routing.residentPresentation != nil else { return }
                    enqueue(.fast(!routing.fastIsOn), session: routing.sessionID)
                })
            }
            menu.addItem(composerMenuItem("more_models", "More models…") {
                SettingsLink.open(.providers)
            })
            addScope("Saved default for Chat", to: menu)
        case .effort:
            if routing.efforts.isEmpty {
                let knownEmpty = routing.presentation?.selectedModel?.supportedReasoningEfforts == []
                addScope(knownEmpty ? "This model has no configurable thinking levels."
                         : "Thinking choices unavailable. Reload Providers to read this model's capabilities.", to: menu)
            }
            for (index, effort) in routing.efforts.enumerated() {
                menu.addItem(composerMenuItem(effort.id, effort.label, selected: index == routing.effortIndex) {
                    enqueue(.reasoning(effort.id), session: routing.sessionID)
                })
            }
        case .trust:
            if appModel.face.slot(.settings).select("trust.hasPolicy", as: SettingsFace.self, { $0?.trust.policy != nil }) == false {
                addScope("Reading the saved posture…", to: menu)
            } else {
                for preset in MobileTrustAction.Preset.allCases {
                    let item = composerMenuItem(preset.rawValue, preset.title,
                                                selected: routing.activeTrustPreset == preset,
                                                enabled: cardState?.savingTrust != true) {
                        guard controlScope.live, routing.sessionID == appModel.activeChatSessionId else { return }
                        cardState?.applyTrust(preset, session: routing.sessionID)
                    }
                    item.toolTip = preset.summary
                    item.subtitle = preset.summary
                    menu.addItem(item)
                }
            }
            addScope("Saved default throughout the app", to: menu)
        case .context: break
        }
        return menu
    }

    private func addModels(_ models: [ModelCatalogItem], provider: String, to menu: NSMenu) {
        let session = appModel.activeChatSessionId
        for model in models {
            menu.addItem(composerMenuItem(provider + ":" + model.id, model.displayName,
                                         selected: model.id == appModel.displayedChatModel && provider == appModel.displayedChatProvider) {
                enqueue(.model(model.id, provider: provider), session: session)
            })
        }
    }

    private func addSubmenu(_ title: String, submenu: NSMenu, to menu: NSMenu, selected: Bool = false) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        item.state = selected ? .on : .off
        menu.addItem(item)
    }

    private func addScope(_ title: String, to menu: NSMenu) {
        menu.addItem(.separator())
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }
}
