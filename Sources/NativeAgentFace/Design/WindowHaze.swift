import NativeAgentShared

// Blueprint: | `WindowHaze.swift` | Mac window haze palette, controls and shared `HazeView` presentation |

import AppKit
import SwiftUI


extension HazeColor {
    var base: Color { swatch }

    var edgeLight: Color {
        switch self {
        case .unavailable: .clear
        case .teal: Color(hex: 0xA0F0E4)
        case .blue: Color(hex: 0xAAC8FF)
        case .violet: Color(hex: 0xCDB9FF)
        case .rose: Color(hex: 0xFFBED2)
        case .amber: Color(hex: 0xFFDCAA)
        case .forest: Color(hex: 0xBEF0C8)
        case .graphite: Color(hex: 0xDCE1EB)
        }
    }

    var swatch: Color { Color(hex: shades[0]) }


    func control(dark: Bool, labelled: Bool) -> NSColor {
        NSColor(Color(hex: dark && !labelled ? shades[0] : shades[1]))
    }
}

struct WindowHaze: View {
    @Environment(AppModel.self) private var appModel: AppModel?
    @FacePreference(HazeColor.key) private var colorRaw = HazeColor.teal.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var sessionId: String? = nil

    var body: some View {
        FacePreferences(keys: [HazeColor.key]) { preferenceContent }
    }

    @ViewBuilder private var preferenceContent: some View {
        if !reduceTransparency {
            HazeLayer(
                color: HazeColor(stored: colorRaw),
                mood: mood,
                dark: colorScheme == .dark,
                still: reduceMotion
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .ignoresSafeArea()
        }
    }

    private var mood: HazeMood {
        guard let appModel else { return .idle }
        let id = sessionId ?? appModel.activeChatSessionId
        return appModel.turnPart("hazeMood", for: id) { turn -> HazeMood in
            guard let turn, turn.isWorking else { return .idle }
            return turn.isReplying ? .replying : .busy
        }
    }
}

private struct HazeLayer: NSViewRepresentable {
    var color: HazeColor
    var mood: HazeMood
    var dark: Bool
    var still: Bool

    func makeNSView(context: Context) -> HazeView { HazeView() }

    func updateNSView(_ view: HazeView, context: Context) {
        view.apply(color: color, mood: mood, dark: dark, still: still)
    }

    static func dismantleNSView(_ view: HazeView, coordinator: ()) { view.teardown() }
}
