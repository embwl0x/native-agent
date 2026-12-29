import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatComposerSettings.swift` | The chat settings row: one rule at every width, a short model name first, then the others leave whole, least needed first, worked out from each piece's own width (`fit`), a width belonging to the words the piece shows and measured once, as it is drawn or, left out, out of sight (`unseen`), so the row is laid out once, never tried whole at every length, and leaves out nothing that would fit, their menus opening from the model's; native menus, context receipt and view-held control requests with checked feedback; its Mac-control and conversation observations run only while its window is seen (ordered in and not occluded), its menu anchors and its registration as the composer `QuietSelfAdmin` serves only while its window is ordered in, and an admitted control request keeps its lifetime |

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
    @State private var windowPresence = (ordered: false, seen: false)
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
    private var controlProblem: String? {
        let session = appModel.activeChatSessionId
        let issues = appModel.face.slot(.settings).select("composer.issues." + session, as: SettingsFace.self) {
            [$0?.providers.error, $0?.providers.sessions[session]?.error, $0?.trust.issue].compactMap { $0 }
        }
        let all = issues + [handoffProblem].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: "\n")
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var room = CGFloat.infinity
    @State private var widths: [String: CGFloat] = [:]

    init(focusWordToken: Int = 0) {
        self.focusWordToken = focusWordToken
    }

    private struct Fit: Hashable {
        enum Word: CaseIterable { case shotgun, context, fast, trust, effort }
        var shortModel: Bool
        var left: Set<Word>

        static let all = [Fit(shortModel: false, left: [])] + (0...Word.allCases.count).map {
            Fit(shortModel: true, left: Set(Word.allCases.prefix($0)))
        }

        var tightest: Bool { left.count == Word.allCases.count }

        func shows(_ word: Word) -> Bool { !left.contains(word) }

        var ring: [ChatComposerCard] {
            (shows(.context) ? [.context] : []) + [.model] + (shows(.effort) ? [.effort] : []) + (shows(.trust) ? [.trust] : [])
        }
    }

    var body: some View {
        let scope = controlScope
        let request = cardState?.controlCommands.first
        let issue = cardState?.controlIssues.first
        FacePreferences(keys: [ShotgunController.enabledKey]) { preferenceContent }
            .background { FaceWindowWatch { windowPresence = ($0, $1) } }
            .modifier(FaceObservation(demand: windowPresence.seen ? .key(.macControl) : nil))
            .modifier(ComposerSessionRefresh(sessionID: appModel.activeChatSessionId, live: chatPageIsVisible && windowPresence.seen))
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
        let fit = self.fit
        return row(fit)
        .background { unseen(fit) }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { room = $0 }
        .font(ShellType.label)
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
                I can read and change files anywhere, run commands, control your Mac and send things out, without asking you first. That includes what \
                can't be undone, such as deleting files, contacts, events and reminders for good or erasing a disk. Files are backed up before I change \
                them. macOS privacy permissions still apply. This stays active until you change Trust.
                """)
        }
    }

    private var fastShows: Bool { appModel.pendingFast(in: routing.sessionID) ?? routing.fastIsOn }
    private var savesModel: Bool { appModel.pendingModel(in: routing.sessionID) != nil }
    private var savesEffort: Bool { appModel.pendingEffort(in: routing.sessionID) != nil }
    private var savesTrust: Bool { cardState?.savingTrust == true }

    private func named(_ piece: String, _ words: String = "", saving: Bool = false) -> String {
        "\(typeSize)|" + piece + (saving ? "|saving|" : "|") + words
    }
    private var problemPiece: String { named("problem") }
    private var handoffPiece: String { named("handoff", appModel.agentDisplayName) }
    private func modelPiece(short: Bool) -> String { named("model", modelWord(short: short), saving: savesModel) }

    private func pieceName(_ word: Fit.Word) -> String? {
        switch word {
        case .shotgun: hudSurfaced ? nil : named("shotgun")
        case .context: named("context", ComposerContextRing.words(appModel.contextStatus(appModel.activeChatSessionId)) ?? "")
        case .fast: fastShows ? named("fast") : nil
        case .trust: named("trust", routing.trustWord, saving: savesTrust)
        case .effort: named("effort", (routing.efforts.map(\.label) + [effortWord]).joined(separator: "|"), saving: savesEffort)
        }
    }

    private var fit: Fit {
        let standing = (controlProblem == nil ? [] : [problemPiece]) + (handoffWouldChange ? [handoffPiece] : [])
        let pieces = Dictionary(uniqueKeysWithValues: Fit.Word.allCases.compactMap { word in pieceName(word).map { (word, $0) } })
        let long = modelPiece(short: false), short = modelPiece(short: true)
        let known = { (names: [String]) in names.reduce(CGFloat.zero) { $0 + (widths[$1] ?? 0) } }
        return Fit.all.first { fit in
            let words: [String] = Fit.Word.allCases.filter(fit.shows).compactMap { pieces[$0] }
            return known(standing) + known([fit.shortModel ? short : long]) + known(words) <= room
        } ?? Fit(shortModel: true, left: Set(Fit.Word.allCases))
    }

    private func piece(_ name: String, fixed: Bool = true, @ViewBuilder _ content: () -> some View) -> some View {
        content()
            .fixedSize(horizontal: fixed, vertical: false)
            .background {
                if fixed { Color.clear.onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths[name] = $0 }.id(name) }
            }
    }

    private func unseen(_ fit: Fit) -> some View {
        let drawn = fit.tightest ? nil : modelPiece(short: fit.shortModel)
        let models = [true, false].filter { short in
            let name = modelPiece(short: short)
            return name != drawn && widths[name] == nil && (short || name != modelPiece(short: true))
        }
        let left = Fit.Word.allCases.filter { word in !fit.shows(word) && pieceName(word).map { widths[$0] == nil } == true }
        return ZStack {
            ForEach(models, id: \.self) { short in
                piece(modelPiece(short: short)) { wordFace(.model, text: modelWord(short: short), saving: savesModel) }
            }
            ForEach(left, id: \.self) { word in
                if let name = pieceName(word) { piece(name) { face(word) } }
            }
        }
        .hidden()
    }

    @ViewBuilder private func face(_ word: Fit.Word) -> some View {
        switch word {
        case .shotgun: shotgunFace
        case .context: joined(contextFace, last: true)
        case .fast: fastFace
        case .trust: joined(wordFace(.trust, text: routing.trustWord, saving: savesTrust))
        case .effort: joined(wordFace(.effort, text: effortWord, saving: savesEffort))
        }
    }

    private func joined(_ word: some View, last: Bool = false) -> some View {
        HStack(spacing: 0) {
            if !last { separator }
            word
            if last { separator }
        }
    }

    private var shotgunFace: some View {
        HeldControlSize { Toggle("Shotgun", isOn: $shotgunEnabled).fixedSize() }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(FaceSwitchTint.on)
            .font(ShellType.label)
            .foregroundStyle(ShellInk.quiet)
    }

    private var fastFace: some View {
        Button {
            guard let presentation = routing.presentation else { return }
            if presentation.contract != nil {
                SettingsLink.open(.bots)
                return
            }
            pick(.fast(false))
        } label: {
            Text("Fast")
                .font(ShellType.label)
                .foregroundStyle(ShellInk.text)
        }
        .buttonStyle(.shellPlain)
        .background(NativeAgentShell.softFill, in: RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous))
        .padding(.trailing, NativeAgentSpacing.md)
    }

    private var contextFace: some View {
        Button {
            toggleContextPopover()
        } label: {
            ComposerContextRing(sessionId: appModel.activeChatSessionId)
        }
        .buttonStyle(.shellPlain)
    }

    private func wordFace(_ card: ChatComposerCard, text: String, saving: Bool) -> some View {
        Button { cardState?.open(card) } label: {
            ZStack {
                if card == .effort { ForEach(routing.efforts, id: \.id) { Text($0.label).hidden() } }
                Text(text).italic(saving).opacity(saving ? 0.6 : 1)
            }
            .font(ShellType.labelMedium)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .buttonStyle(.shellPlain)
    }

    private func row(_ fit: Fit) -> some View {
        HStack(spacing: 0) {
            if let controlProblem {
                piece(problemPiece) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(ShellInk.trouble)
                        .help(controlProblem)
                        .accessibilityLabel(controlProblem)
                        .padding(.trailing, NativeAgentSpacing.md)
                }
            }
            if handoffWouldChange {
                piece(handoffPiece) {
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
            }
            if fit.shows(.shotgun), let name = pieceName(.shotgun) {
                piece(name) {
                    shotgunFace
                    .help("""
                        On: when I start driving the Mac, this window steps aside into Shotgun, a small chat you can keep typing in. Off: I work in the \
                        background and this window stays put. Its shortcut (Settings) or View ▸ Show Shotgun shows it either way.
                        """)
                    .accessibilityIdentifier("chat.composer.shotgun")
                }
            }
            Spacer(minLength: 0)

            if fit.shows(.fast), let name = pieceName(.fast) {
                piece(name) {
                    fastFace
                    .help(routing.isBotConversation ? "Fast is on for this helper. Tell me in chat to change it." : "Fast is on. Click to turn it off.")
                    .accessibilityIdentifier("chat.composer.fast")
                    .accessibilityLabel("Fast is on")
                    .accessibilityHint(routing.isBotConversation ? "Opens Helpers" : "Turns Fast off")
                }
            }

            if fit.shows(.context), let name = pieceName(.context) {
                piece(name) { joined(contextRing(fit).ownControl(.context), last: true) }
            }

            piece(modelPiece(short: fit.shortModel), fixed: !fit.tightest) {
                word(.model, text: modelWord(short: fit.shortModel), saving: savesModel, fit: fit,
                     help: routing.isBotConversation ? "This conversation uses its helper's model. Tell me in chat to change it."
                         : "\(appModel.displayedChatProvider) · \(appModel.displayedChatModel). Choose the model for Chat.",
                     identifier: "chat.composer.model")
                    .background {
                        ForEach(ChatComposerCard.allCases.filter { !fit.ring.contains($0) }, id: \.self) { menuAnchor($0) }
                    }
                    .ownControl(.model)
            }

            if fit.shows(.effort), let name = pieceName(.effort) {
                piece(name) {
                    joined(word(.effort, text: effortWord, saving: savesEffort, fit: fit,
                                help: routing.isBotConversation ? "This conversation uses its helper's thinking level. Tell me in chat to change it."
                                    : "How much thinking I spend on a turn.",
                                identifier: "chat.composer.effort")
                        .ownControl(.thinking))
                }
            }

            if fit.shows(.trust), let name = pieceName(.trust) {
                piece(name) {
                    joined(word(.trust, text: routing.trustWord, saving: savesTrust, fit: fit,
                                help: "Your saved permissions, used throughout the app.",
                                identifier: "chat.composer.trust")
                        .ownControl(.trust))
                }
            }
        }
    }

    private func enqueue(_ operation: ComposerControlCommand.Operation) {
        guard controlScope.live else { return }
        cardState?.enqueueControl(operation, session: appModel.activeChatSessionId)
    }

    private func pick(_ pick: ChatChoicePick, in session: String? = nil) {
        let session = session ?? appModel.activeChatSessionId
        guard controlScope.live, session == appModel.activeChatSessionId else { return }
        cardState?.dismiss()
        appModel.pickChoice(pick, in: session) { [weak cardState] in cardState?.controlIssues.append(.init(id: UUID(), message: $0)) }
    }

    private var effortWord: String {
        appModel.pendingEffort(in: routing.sessionID).flatMap { picked in routing.efforts.first { $0.id == picked }?.label } ?? routing.effortWord
    }

    private func modelWord(short: Bool) -> String {
        let name = appModel.pendingModel(in: routing.sessionID).map { picked in
            ComposerModelChoice.all(routing).first { $0.id == picked }?.name ?? String(picked.drop { $0 != ":" }.dropFirst())
        } ?? routing.modelWord
        return short ? Self.shortModelWord(name) : name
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

    private func contextRing(_ fit: Fit) -> some View {
        contextFace
        .background {
            if isActive(.context) {
                RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous)
                    .fill(NativeAgentShell.softFill)
            }
        }
        .buttonFocusable()
        .focused($focusedWord, equals: .context)
        .background { menuAnchor(.context) }
        .accessibilityIdentifier("chat.composer.context")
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
        .onKeyPress(keys: [.tab, .backTab]) { press in tab(.context, press, fit) }
    }

    private func toggleContextPopover() {
        if isActive(.context) { cardState?.dismiss() }
        else { cardState?.open(.context) }
    }

    @ViewBuilder
    private func menuAnchor(_ card: ChatComposerCard) -> some View {
        switch card {
        case .effort, .trust: ComposerMenuAnchor(card: card, state: cardState, live: live, build: { makeMenu(card) })
        case .model:
            ComposerMenuAnchor(card: card, state: cardState, live: live, rows: modelRows)
                .popover(isPresented: shown(card), arrowEdge: .top) {
                    if let cardState {
                        ComposerModelPicker(routing: routing, cards: cardState, shotgun: hudSurfaced ? nil : $shotgunEnabled) { pick($0) }
                    }
                }
        case .context:
            ComposerMenuAnchor(card: card, state: cardState, live: live)
                .popover(isPresented: shown(card), arrowEdge: .top) {
                    if let cardState {
                        ComposerContextReceiptCard(sessionId: appModel.activeChatSessionId, shell: cardState)
                            .padding(NativeAgentSpacing.md)
                            .frame(width: NativeAgentShellLayout.popoverWidth + NativeAgentSpacing.md * 2)
                    }
                }
        }
    }

    private func shown(_ card: ChatComposerCard) -> Binding<Bool> {
        Binding(get: { isActive(card) }, set: { if !$0, isActive(card) { cardState?.dismiss() } })
    }

    private func modelRows() -> [ComposerShellRow] {
        let current = appModel.displayedChatProvider + ":" + appModel.displayedChatModel
        return ComposerModelChoice.all(routing).map {
            ComposerShellRow(id: $0.id, label: $0.source + " → " + $0.name, isSelected: $0.id == current)
        }
    }

    private func tab(_ card: ChatComposerCard, _ press: KeyPress, _ fit: Fit) -> KeyPress.Result {
        let ring = fit.ring
        guard let index = ring.firstIndex(of: card) else { return .ignored }
        let next = index + (press.modifiers.contains(.shift) ? -1 : 1)
        guard ring.indices.contains(next) else { return .ignored }
        cardState?.dismiss()
        focusedWord = ring[next]
        return .handled
    }

    private static func shortModelWord(_ name: String) -> String {
        let words = name.split(separator: " ")
        guard words.count > 2, words[0].allSatisfy(\.isLetter), words[1].first?.isLetter == true else { return name }
        return words.dropFirst().joined(separator: " ")
    }

    private func word(_ card: ChatComposerCard, text: String, saving: Bool, fit: Fit, help: String, identifier: String) -> some View {
        wordFace(card, text: text, saving: saving)
        .buttonFocusable()
        .focused($focusedWord, equals: card)
        .background { menuAnchor(card) }
        .help(saving ? "Saving " + text : help)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(text)
        .accessibilityValue(saving ? "Saving" : "")
        .accessibilityHint("Opens a menu. " + help)
        .onKeyPress(.space) { cardState?.open(card); return .handled }
        .onKeyPress(.return) { cardState?.open(card); return .handled }
        .onKeyPress(keys: [.tab, .backTab]) { tab(card, $0, fit) }
    }

    private func makeMenu(_ card: ChatComposerCard) -> NSMenu {
        let routing = self.routing
        let menu = NSMenu()
        menu.autoenablesItems = false
        switch card {
        case .effort:
            guard routing.residentPresentation != nil else {
                addScope(routing.isBotConversation ? "This conversation uses its helper's thinking level. Tell me in chat to change it."
                         : "Reading the thinking levels…", to: menu)
                break
            }
            if routing.efforts.isEmpty {
                let knownEmpty = routing.presentation?.selectedModel?.supportedReasoningEfforts == []
                addScope(knownEmpty ? "This model has no configurable thinking levels."
                         : "Thinking choices unavailable. Reload Providers to read this model's capabilities.", to: menu)
            }
            for (index, effort) in routing.efforts.enumerated() {
                menu.addItem(composerMenuItem(effort.id, effort.label, selected: index == routing.effortIndex) {
                    pick(.effort(effort.id), in: routing.sessionID)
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
        case .context, .model: break
        }
        return menu
    }

    private func addScope(_ title: String, to menu: NSMenu) {
        menu.addItem(.separator())
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }
}
