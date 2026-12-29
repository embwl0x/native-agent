import NativeAgentShared
import SwiftUI
// Blueprint: | `VoiceKey.swift` | The one voice key in the composer: hold or choose Say one message to say one thing, tap to keep the line open and tap to end it, slide away to cancel; lit in the agent's own light by the voice it hears, or, as a speaker, by the one it speaks until a tap turns it off |

struct VoiceKey: View {
    private static let reach: CGFloat = 70

    let box: ChatBox
    private let line = VoiceLine.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isTouched = false

    var body: some View {
        let operation = line.operation
        let off = operation == .stopVoice
        let symbol = line.paused != nil ? "power" : off ? "speaker.wave.2.fill" : "waveform"
        Image(systemName: symbol)
            .font(.system(size: off ? 16 : 18, weight: .semibold))
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .foregroundStyle(operation != nil ? .white : AlivePalette.text)
            .frame(width: 44, height: 44)
            .background {
                Circle()
                    .fill(HazeColor(stored: PhoneLook.shared.haze).control(dark: colorScheme == .dark, labelled: true))
                    .scaleEffect(reduceMotion ? 1 : 0.82 + 0.36 * CGFloat(energy))
                    .opacity(operation != nil ? line.isSlidAway ? 0.35 : 1 : 0)
                    .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: energy)
            }
            .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: line.phase)
            .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: operation)
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: line.isSlidAway)
            .contentShape(Circle())
            .gesture(press)
            .onChange(of: isTouched) { _, touched in if !touched { line.touchWasTaken() } }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(operation?.label ?? "Talk to \(line.agentName)")
            .accessibilityValue(line.status)
            .accessibilityHint(hint)
            .accessibilityAction { line.tap(from: box) }
            .accessibilityActions {
                if operation == nil, line.permission == nil, !ChatSample.isOn {
                    Button("Say one message") { line.sayOneMessage(from: box) }
                }
            }
    }

    private var hint: String {
        switch line.operation {
        case .stopVoice:
            return line.paused == nil ? "Closes the microphone and leaves my answer in Chat." : "Keeps the microphone closed after the interruption."
        case .finish: return "Sends what you said and closes the microphone."
        case nil:
            if line.permission != nil { return "Finish setting up voice, then press again." }
            return VoicePermission.isGiven ? "Tap to keep talking. For one message, choose Say one message, then Finish talking." : "Set up voice, then press again."
        }
    }

    private var energy: Float { line.operation == .stopVoice ? line.playback.pulse : line.level }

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
