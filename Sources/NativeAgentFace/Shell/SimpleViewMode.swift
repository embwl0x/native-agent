import SwiftUI
import NativeAgentShared

// Blueprint: | `SimpleViewMode.swift` | `ViewModeSwitch`: Simple/Advanced/Agent/HUD as words with the "here" bar in the title band, and shared top chrome placement |


struct ViewModeSwitch: View {
    @FacePreference(SimpleViewMode.key) private var raw = ""

    var body: some View {
        HStack(spacing: NativeAgentSpacing.md) {
            FacePreferenceIssue(key: SimpleViewMode.key)
            ShellTabs(
                tabs: SimpleViewMode.choices.map { ShellTab(key: $0, title: SimpleViewMode.title($0)) },
                selection: Binding(get: { SimpleViewMode.faceSelection(raw) }, set: { raw = $0 }),
                label: "View"
            )
            .fixedSize()
            .ownControl(.view)
        }
    }
}

extension View {
    func viewModeSwitch(visible: Bool) -> some View {
        overlay {
            if visible {
                VStack(spacing: 0) {
                    HStack { Spacer(); ViewModeSwitch() }
                        .frame(height: NativeAgentShellLayout.titleBarInset)
                    Spacer()
                }
                .padding(.trailing, NativeAgentSpacing.lg)
                .ignoresSafeArea(edges: .top)
            }
        }
    }
}

extension SimpleViewMode {
    static func faceSelection(_ raw: String) -> String { choices.contains(raw) ? raw : "unavailable" }
    static func title(_ mode: String) -> String { mode == hud ? "HUD" : mode.capitalized }
}

private let simpleTopFade = NativeAgentSpacing.xl

extension View {
    func roomTopChrome<Chrome: View>(@ViewBuilder _ chrome: () -> Chrome) -> some View {
        mask(alignment: .top) {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: simpleTopFade)
                Color.black
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .safeAreaInset(edge: .top, spacing: 0, content: chrome)
    }
}

extension EnvironmentValues {
    @Entry var layoutProfile = SimpleViewMode.advanced
}
