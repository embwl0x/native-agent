import NativeAgentShared
import SwiftUI
// Blueprint: | `VoiceKey.swift` | The one voice key in the composer: hold to say one thing, tap to keep the line open and tap to end it, slide away to cancel; lit in the agent's own light by the voice it hears or speaks |

struct VoiceKey: View {
    private static let reach: CGFloat = 70

    let box: ChatBox
    private let line = VoiceLine.shared
    @AppStorage(HazeColor.key) private var light = HazeColor.defaultValue.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isTouched = false

    var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(isLit ? .white : AlivePalette.text)
            .frame(width: 44, height: 44)
            .background {
                Circle()
                    .fill(HazeColor(stored: light).control(dark: colorScheme == .dark, labelled: true))
                    .scaleEffect(reduceMotion ? 1 : 0.82 + 0.36 * CGFloat(energy))
                    .opacity(isLit ? line.isSlidAway ? 0.35 : 1 : 0)
                    .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: energy)
            }
            .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: line.phase)
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: line.isSlidAway)
            .contentShape(Circle())
            .gesture(press)
            .onChange(of: isTouched) { _, touched in if !touched { line.touchWasTaken() } }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(line.phase == .open ? "Finish talking" : "Talk to \(line.agentName)")
            .accessibilityValue(line.status)
            .accessibilityHint(line.phase == .open ? "Sends what you said and closes the microphone"
                : "Keeps the microphone open and answers aloud. Touch and hold to say one thing.")
            .accessibilityAction { line.tap(from: box) }
    }

    private var isLit: Bool { line.phase != .closed }

    private var energy: Float { line.phase == .answering ? line.playback.pulse : line.level }

    private var press: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($isTouched) { _, touched, _ in touched = true }
            .onChanged { drag in
                line.press(from: box)
                let isAway = Self.isAway(drag)
                if line.isSlidAway != isAway, line.phase == .held { line.isSlidAway = isAway }
            }
            .onEnded { line.release(away: Self.isAway($0)) }
    }

    private static func isAway(_ drag: DragGesture.Value) -> Bool {
        hypot(drag.translation.width, drag.translation.height) > reach
    }
}
