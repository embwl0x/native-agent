import SwiftUI
import NativeAgentShared

// Blueprint: | `SimpleViewMode.swift` | `ViewModeSwitch`: Simple/Advanced/Agent/HUD selection and shared top chrome placement |


struct ViewModeSwitch: View {
    @FacePreference(SimpleViewMode.key) private var raw = ""

    var body: some View {
        FacePreferences(keys: [SimpleViewMode.key]) { preferenceContent }
    }

    private var preferenceContent: some View {
        Picker("View", selection: Binding(
            get: { SimpleViewMode.faceSelection(raw) },
            set: { raw = $0 }
        )) {
            ForEach(SimpleViewMode.choices, id: \.self) { mode in
                Text(mode == SimpleViewMode.hud ? "HUD" : mode.capitalized).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .neutralSegments()
        .ownControl(.view)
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
                .padding(.trailing, 14)
                .ignoresSafeArea(edges: .top)
            }
        }
    }
}

extension SimpleViewMode {
    static func faceSelection(_ raw: String) -> String { choices.contains(raw) ? raw : "unavailable" }
}

private let simpleTopFade: CGFloat = 24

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
