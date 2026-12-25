import NativeAgentShared
import Network
import SwiftUI
import UIKit
// Blueprint: | `TranscriptAliveView.swift` | A movie or a 3D object in the phone's conversation while it is in sight, the app in front and nothing open over it: its file from this phone, else brought from the conversation once the network costs nothing, or at once when it is pressed, with how far it has come and what stopped it |

struct TranscriptAliveView: View {
    private enum Ask { case whenFree, now }

    private struct Wish: Equatable {
        let seen: Bool
        let ask: Ask?
    }

    let shape: ThingShape
    let inSight: Bool
    let opens: () -> Void
    @State private var fetch: MadeFetch
    @State private var ask: Ask?
    @State private var awake = true

    init(thing: MadeThing, source: ConversationFile.Source, shape: ThingShape, inSight: Bool, opens: @escaping () -> Void) {
        self.shape = shape
        self.inSight = inSight
        self.opens = opens
        _fetch = State(initialValue: MadeFetch.of(thing, source: source))
    }

    private var seen: Bool { inSight && awake && PhoneRoom.shared.covering == nil }

    var body: some View {
        ThingAlive(shape, file: fetch.file, shown: seen, wanted: { pressed in if ask != .now { ask = pressed ? .now : .whenFree } }) { _ in opens() }
            .overlay(alignment: .bottomLeading) {
                if ask == .now, fetch.file == nil {
                    Group {
                        if let trouble = fetch.trouble { Text(trouble).font(.caption) }
                        else { ProgressView(value: fetch.here).frame(width: 72) }
                    }
                    .foregroundStyle(.white).tint(.white)
                    .padding(NativeAgentSpacing.sm)
                    .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: NativeAgentRadius.inline, style: .continuous))
                    .padding(NativeAgentSpacing.sm)
                    .allowsHitTesting(false)
                }
            }
            .task(id: Wish(seen: seen, ask: ask)) {
                guard seen, let ask else { return }
                await fetch.glance()
                guard fetch.file == nil else { return }
                if ask == .whenFree {
                    for await path in NWPathMonitor() where path.status == .satisfied && !path.isExpensive && !path.isConstrained { break }
                }
                guard !Task.isCancelled else { return }
                await fetch.open(quietly: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in awake = false }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in awake = true }
    }
}
