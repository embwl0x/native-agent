import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `VoiceWords.swift` | What is being said on the voice line right now, drawn as the user's own words at the end of the conversation, with why the line stopped when it did and the pairing it needs |

struct VoiceWords: View {
    private static let tallest: CGFloat = 168

    private let line = VoiceLine.shared
    @Environment(PairingStore.self) private var pairingStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var height: CGFloat = 22

    var body: some View {
        let speaks = !line.words.isEmpty
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if let notice = line.notice {
                why(notice).transition(NativeAgentMotion.fade)
            }
            if speaks || caption != nil {
                said.transition(NativeAgentMotion.fade)
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: speaks)
        .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: line.notice)
        .onChange(of: pairingStore.isPaired, initial: true) { _, isPaired in if isPaired { closePairing() } }
        .sheet(isPresented: Binding(get: { line.showsPairing && !pairingStore.isPaired }, set: { line.showsPairing = $0 })) {
            PairingView(onSkip: { line.showsPairing = false }, onPaired: { closePairing() })
        }
    }

    private func closePairing() {
        line.showsPairing = false
        if line.notice?.opens == .pairing { line.notice = nil }
    }

    private func why(_ notice: VoiceLine.Notice) -> some View {
        let action: (title: String, handler: () -> Void)? = switch notice.opens {
        case .settings: (title: "Open Settings", handler: { openSettings() })
        case .pairing: (title: "Pair with Mac", handler: { line.showsPairing = true })
        case nil: nil
        }
        return AliveNotice(message: notice.words, systemImage: "mic.slash", action: action,
                           dismissLabel: "Dismiss voice notice", onDismiss: { line.notice = nil })
    }

    private var said: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if !line.words.isEmpty {
                ScrollView {
                    Text(line.words)
                        .foregroundStyle(AlivePalette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
                .frame(height: min(max(height, 22), Self.tallest))
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .scrollBounceBehavior(.basedOnSize)
                .opacity(line.isSlidAway ? 0.4 : 1)
            }
            if let caption {
                Text(caption).font(.footnote).foregroundStyle(AlivePalette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(line.paused == nil ? "You are saying" : "Voice")
        .accessibilityValue([line.words, caption].compactMap(\.self).joined(separator: ". "))
    }

    private var caption: String? {
        if line.paused != nil { return "Listening paused. Tap to turn voice off." }
        if line.isSlidAway { return "Let go to cancel" }
        if let preparation = line.preparation { return preparation }
        guard line.phase == .answering, !line.words.isEmpty else { return nil }
        return line.status
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
