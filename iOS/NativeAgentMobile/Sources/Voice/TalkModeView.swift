import SwiftUI
import UIKit
import NativeAgentShared
// Blueprint: | `TalkModeView.swift` | Haze call face, latest words and mute/end; accessible motion/transparency and speaking presence |

struct TalkModeView: View {
    let talk: TalkModeController
    @AppStorage(HazeColor.key) private var hazeRaw = HazeColor.defaultValue.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 34

    private var shades: [Color] { HazeColor(stored: hazeRaw).shades.map { Color(hex: $0) } }
    private var level: CGFloat {
        CGFloat(talk.isSpeaking ? talk.speechPulse : (talk.isMuted ? 0 : talk.inputLevel))
    }

    var body: some View {
        ZStack {
            AliveRoom(mood: talk.isSpeaking ? .replying : .idle)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 8) {
                        header
                        presence
                            .containerRelativeFrame(.vertical) { height, _ in min(300, height * 0.4) }
                        captions
                    }
                    .padding(.top, 28)
                    .padding(.horizontal, 28)
                }
                .scrollBounceBehavior(.basedOnSize)
                controls.padding(.top, 24).padding(.bottom, 16)
            }
        }
        .interactiveDismissDisabled()
    }

    private var header: some View {
        VStack(spacing: 6) {
            Text(talk.agentName)
                .font(.system(size: titleSize, weight: .regular, design: .serif))
                .multilineTextAlignment(.center)
            HStack(spacing: 6) {
                if let start = talk.startedAt { Text(start, style: .timer).monospacedDigit() }
                if talk.startedAt != nil, !talk.status.isEmpty { Text("·") }
                if !talk.status.isEmpty { Text(talk.status).lineLimit(1) }
            }
            .font(.footnote)
            .foregroundStyle(AlivePalette.secondary)
        }
        .foregroundStyle(AlivePalette.text)
        .accessibilityElement(children: .combine)
    }

    private var presence: some View {
        GeometryReader { proxy in
            let scale = max(0, min(1, proxy.size.height / 300))
            TimelineView(.animation(minimumInterval: 1.0 / 30,
                                    paused: reduceMotion || scenePhase != .active || !(talk.isActive || talk.isStarting))) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let breath = reduceMotion ? 0 : CGFloat((sin(t * 2 * .pi / 4.5) + 1) / 2)
                let lift = reduceMotion ? 0 : level
                ZStack {
                    Circle()
                        .fill(shades[0].opacity(talk.isSpeaking ? 0.45 : 0.30))
                        .frame(width: 270, height: 270)
                        .blur(radius: 52)
                        .scaleEffect(1 + 0.06 * breath + 0.28 * lift)
                    Circle()
                        .fill(RadialGradient(colors: [shades[2].opacity(0.95), shades[1].opacity(0.70)],
                                             center: .center, startRadius: 6, endRadius: 82))
                        .frame(width: 148, height: 148)
                        .blur(radius: 5)
                        .scaleEffect(1 + 0.03 * breath + 0.18 * lift)
                    Circle()
                        .stroke(.white.opacity(talk.isSpeaking ? 0.32 : 0.14), lineWidth: 1)
                        .frame(width: 148, height: 148)
                        .scaleEffect(1 + 0.03 * breath + 0.18 * lift)
                }
                .scaleEffect(scale)
                .opacity(talk.isActive || talk.isStarting ? 1 : 0.45)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
    }

    private var captions: some View {
        VStack(alignment: .leading, spacing: 16) {
            line(talk.agentName, talk.agentCaption, emphasized: true)
            line("You", talk.userCaption, emphasized: false)
            if let error = talk.error {
                AliveNotice(message: error, systemImage: "exclamationmark.circle", tone: .attention)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func line(_ who: String, _ text: String, emphasized: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(who).font(.caption.weight(.semibold)).foregroundStyle(AlivePalette.secondary)
            Text(text.isEmpty ? "…" : text)
                .font(emphasized ? .title3 : .body)
                .foregroundStyle(emphasized ? AlivePalette.text : AlivePalette.secondary)
                .lineLimit(4)
                .truncationMode(.head)
                .contentTransition(.opacity)
        }
        .accessibilityElement(children: .combine)
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 40) {
            HStack(spacing: 56) {
                Button { talk.toggleMute() } label: {
                    control(talk.isMuted ? "mic.slash.fill" : "mic.fill", label: talk.isMuted ? "Unmute" : "Mute")
                        .aliveGlass(in: Circle(), interactive: true)
                }
                .disabled(!talk.isActive)
                Button { talk.end() } label: {
                    control("phone.down.fill", label: talk.isActive || talk.isStarting ? "End" : "Back to chat")
                        .foregroundStyle(.white)
                        .aliveGlass(in: Circle(), interactive: true, tint: .red)
                }
                .disabled(talk.isEnding)
            }
        }
        .buttonStyle(.plain)
    }

    private func control(_ symbol: String, label: String) -> some View {
        Image(systemName: symbol)
            .font(.title2)
            .frame(width: 68, height: 68)
            .contentShape(Circle())
            .accessibilityLabel(label)
    }
}
