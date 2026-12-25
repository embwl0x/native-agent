import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `ComposerModelPicker.swift` | `ComposerModelPicker`: the model's menu: one searchable list of every model with its provider beside it, a pick shown at once and marked while it is saved, and every other chat setting under it, so a setting the row had no room for is still one step away; `ComposerModelChoice`: one model of one provider |

struct ComposerModelChoice: Identifiable, Equatable {
    let id: String
    let model: String
    let provider: String
    let name: String
    let source: String

    @MainActor
    static func all(_ routing: QuietComposerCommands.Routing) -> [ComposerModelChoice] {
        routing.providerGroups.flatMap { group -> [ComposerModelChoice] in
            let shelves = group.vendorGroups?.map { (source: group.provider + " · " + $0.provider, models: $0.models) }
                ?? [(source: group.provider, models: group.models)]
            return shelves.flatMap { shelf in
                shelf.models.map {
                    ComposerModelChoice(id: group.id + ":" + $0.id, model: $0.id, provider: group.id, name: $0.displayName, source: shelf.source)
                }
            }
        }
    }

    func matches(_ words: [Substring]) -> Bool {
        words.allSatisfy { name.localizedStandardContains($0) || source.localizedStandardContains($0) || model.localizedStandardContains($0) }
    }
}

struct ComposerModelPicker: View {
    @Environment(AppModel.self) private var appModel
    let routing: QuietComposerCommands.Routing
    let cards: ComposerShellState
    let shotgun: Binding<Bool>?
    let choose: (ChatChoicePick) -> Void
    @State private var query = ""
    @State private var marked: String?
    @State private var pointer = NSEvent.mouseLocation
    @FocusState private var searching: Bool

    var body: some View {
        let all = ComposerModelChoice.all(routing)
        let words = query.split(whereSeparator: \.isWhitespace)
        let shown = words.isEmpty ? all : all.filter { $0.matches(words) }
        let current = appModel.pendingModel(in: routing.sessionID) ?? appModel.displayedChatProvider + ":" + appModel.displayedChatModel
        let mark = shown.first { $0.id == marked }?.id ?? shown.first { $0.id == current }?.id ?? shown.first?.id
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if routing.isBotConversation {
                Text("This conversation uses its helper’s model. Tell me in chat to change it.")
                    .foregroundStyle(ShellInk.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Helpers") { SettingsLink.open(.bots) }.buttonStyle(.shellPlain)
            } else {
                TextField("Search models", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searching)
                    .onSubmit { if let pick = shown.first(where: { $0.id == mark }) { take(pick) } }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                        guard let index = shown.firstIndex(where: { $0.id == mark }) else { return .ignored }
                        marked = shown[min(max(index + (press.key == .upArrow ? -1 : 1), 0), shown.count - 1)].id
                        return .handled
                    }
                list(shown, current: current, mark: mark)
                if let choice = shown.first(where: { $0.id == mark }) {
                    Text(sharing(choice.provider)).font(ShellType.caption).foregroundStyle(ShellInk.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if routing.selectedModelSupportsFast {
                    Toggle("Fast", isOn: Binding(get: { appModel.pendingFast(in: routing.sessionID) ?? routing.fastIsOn }, set: { choose(.fast($0)) }))
                        .toggleStyle(.switch)
                }
            }
            Divider()
            setting("Thinking", routing.effortWord) { cards.open(.effort) }
            setting("Trust", routing.trustWord) { cards.open(.trust) }
            setting("Context", "What I last read") { cards.open(.context) }
            if let shotgun { Toggle("Shotgun", isOn: shotgun).toggleStyle(.switch) }
            Divider()
            Button("More models…") { SettingsLink.open(.providers) }.buttonStyle(.shellPlain)
        }
        .font(ShellType.label)
        .controlSize(.mini)
        .tint(FaceSwitchTint.on)
        .padding(NativeAgentSpacing.md)
        .frame(width: NativeAgentShellLayout.popoverWidth + NativeAgentSpacing.md * 2)
        .onAppear { searching = true }
        .onChange(of: query) { marked = nil }
        .onExitCommand { cards.dismiss() }
    }

    private func sharing(_ provider: String) -> String {
        let snapshot = appModel.face.slot(.settings).select("providers.chatRouting", as: SettingsFace.self) { $0?.providers.snapshot?.routing }
        guard let pins = snapshot?.pinnedProviders, let snapshot else { return "I’m reading which work follows Chat." }
        let account = ProviderInfo.accountRoute
        var parts = ["Chat", "helpers following Chat"]
        for group in [ProviderSurfaceGroups.work, ProviderSurfaceGroups.mind] {
            let name = group.id == ProviderSurfaceGroups.mind.id ? "Mind" : group.title
            let matching = group.surfaces.filter { surface in
                snapshot.unusablePicks[surface] == nil && account(pins[surface] ?? provider) == account(provider)
            }
            if matching.count == group.surfaces.count { parts.append(name) }
            else if !matching.isEmpty { parts.append("part of " + name) }
        }
        let mind = ProviderSurfaceGroups.mind.surfaces.first.flatMap { pins[$0] }
        let hour = ProviderSurfaceGroups.hourSurface
        if snapshot.unusablePicks[hour] == nil, account(pins[hour] ?? mind ?? provider) == account(provider) { parts.append("My hour") }
        let name = routing.providerGroups.first { $0.id == provider }?.provider ?? provider
        return "I’ll use \(name) for " + parts.joined(separator: ", ") + "."
    }

    private func list(_ shown: [ComposerModelChoice], current: String, mark: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if shown.isEmpty {
                        Text(query.isEmpty ? "I’m still reading the models." : "No model matches “\(query)”.").foregroundStyle(ShellInk.quiet)
                    }
                    ForEach(shown) { choice in
                        Button { take(choice) } label: { row(choice, current: choice.id == current, marked: choice.id == mark) }
                            .buttonStyle(.plain)
                            .onContinuousHover { phase in
                                guard case .active = phase, NSEvent.mouseLocation != pointer else { return }
                                pointer = NSEvent.mouseLocation
                                if marked != choice.id { marked = choice.id }
                            }
                            .id(choice.id)
                            .accessibilityAddTraits(choice.id == current ? .isSelected : [])
                    }
                }
            }
            .frame(height: NativeAgentShellLayout.menuMaxHeight)
            .onChange(of: mark, initial: true) { _, mark in if let mark { proxy.scrollTo(mark) } }
        }
    }

    private func row(_ choice: ComposerModelChoice, current: Bool, marked: Bool) -> some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Image(systemName: "checkmark").font(ShellType.caption).opacity(current ? 1 : 0).accessibilityHidden(true)
            Text(choice.name).foregroundStyle(ShellInk.text).lineLimit(1).layoutPriority(1)
            Spacer(minLength: NativeAgentSpacing.sm)
            Text(choice.source).font(ShellType.caption).foregroundStyle(ShellInk.quiet).lineLimit(1)
        }
        .padding(.horizontal, NativeAgentSpacing.sm)
        .padding(.vertical, NativeAgentSpacing.xs)
        .background(marked ? NativeAgentShell.softFill : .clear, in: RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func setting(_ name: String, _ value: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack {
                Text(name).foregroundStyle(ShellInk.text)
                Spacer(minLength: NativeAgentSpacing.sm)
                Text(value).foregroundStyle(ShellInk.quiet).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func take(_ choice: ComposerModelChoice) { choose(.model(choice.model, provider: choice.provider)) }
}
