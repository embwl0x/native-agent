import AVFoundation
import Combine
import CoreMedia
import Foundation
import Observation
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `ThingAlive.swift` | `ThingAlive`: what lies over the first picture of a thing in the conversation while somebody can see it, on the Mac and the phone: a movie playing muted and round again, heard when its one button is pressed, a 3D object turned by a drag (`SolidInPlace`), a sound played by a press with a line where it stands on its wave; nothing of it exists out of sight, a movie goes on from where it stood when it is seen again, muted; a file not here yet is asked for as it is seen, and again as it is pressed, and under Reduce Motion or Low Power Mode it stands on its first picture until it is pressed |

public struct ThingAlive: View {
    private let shape: ThingShape
    private let file: URL?
    private let shown: Bool
    private let wanted: (Bool) -> Void
    private let pressed: (Int) -> Void
    @State private var saving = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ shape: ThingShape, file: URL?, shown: Bool, wanted: @escaping (Bool) -> Void = { _ in }, pressed: @escaping (Int) -> Void) {
        (self.shape, self.file, self.shown) = (shape, file, shown)
        (self.wanted, self.pressed) = (wanted, pressed)
    }

    public var body: some View {
        Group {
            switch shape.kind {
            case .movie: MovieInPlace(file: file, shown: shown, calm: saving || reduceMotion, wanted: { wanted(true) })
            case .model: SolidInPlace(file: file, shown: shown, calm: saving || reduceMotion, pressed: pressed)
            case .sound: SoundInPlace(file: file, shown: shown, seconds: shape.seconds ?? 0, wanted: { wanted(true) })
            case .picture, .document, .page: EmptyView()
            }
        }
        .onChange(of: shown && file == nil && (shape.kind == .model || shape.kind == .movie && !saving && !reduceMotion), initial: true) { if $1 { wanted(false) } }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            saving = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}

extension ThingShape {
    public var moves: Bool { kind == .movie || kind == .model || kind == .sound }
}

private struct SoundInPlace: View {
    let file: URL?
    let shown: Bool
    let seconds: Double
    let wanted: () -> Void
    @State private var play = MoviePlay()
    @State private var plays = false

    private var wish: MoviePlay.Wish? { shown && plays ? file.map { MoviePlay.Wish(file: $0, heard: true) } : nil }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            GeometryReader { place in
                Rectangle().fill(.white).frame(width: 1.5)
                    .offset(x: place.size.width * min(1, play.at / max(seconds, 0.01)))
                    .opacity(play.at > 0 ? 1 : 0)
            }
            .allowsHitTesting(false)
            if let item = play.player?.currentItem {
                Color.clear.allowsHitTesting(false)
                    .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
                        .receive(on: DispatchQueue.main)) { _ in
                        plays = false
                        play.over()
                    }
                    .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { if $0 == .failed { play.failed() } }
            }
            if let failure = play.failure {
                Text(failure).font(.caption).foregroundStyle(.white).padding(NativeAgentSpacing.sm)
            } else {
                Button {
                    if file == nil { wanted() }
                    plays.toggle()
                } label: {
                    Image(systemName: plays ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(.black.opacity(0.5), in: Circle())
                        .padding(NativeAgentSpacing.sm).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(plays ? "Pause" : "Play")
            }
        }
        .onChange(of: wish, initial: true) { _, now in play.follow(now, tracking: true) }
        .onChange(of: shown) { _, now in if !now { plays = false } }
        .onDisappear { plays = false; play.follow(nil) }
    }
}

private struct MovieInPlace: View {
    let file: URL?
    let shown: Bool
    let calm: Bool
    let wanted: () -> Void
    @State private var play = MoviePlay()
    @State private var heard = false

    private var wish: MoviePlay.Wish? {
        guard shown, heard || !calm, let file else { return nil }
        return MoviePlay.Wish(file: file, heard: heard)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear.allowsHitTesting(false)
            if let player = play.player, let item = player.currentItem {
                MovieScreen(player: player).allowsHitTesting(false)
                    .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
                        .receive(on: DispatchQueue.main)) { _ in play.again() }
                    .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { if $0 == .failed { play.failed() } }
            }
            if let failure = play.failure {
                Text(failure).font(.caption).foregroundStyle(.white).padding(NativeAgentSpacing.xs)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: NativeAgentRadius.inline, style: .continuous))
                    .padding(NativeAgentSpacing.sm)
            } else {
                Button {
                    if file == nil { wanted() }
                    heard.toggle()
                } label: {
                    Image(systemName: heard ? "speaker.wave.2.fill" : calm || file == nil ? "play.fill" : "speaker.slash.fill")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(.black.opacity(0.5), in: Circle())
                        .padding(NativeAgentSpacing.sm).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(heard ? "Mute" : "Play with sound")
            }
        }
        .onChange(of: wish, initial: true) { _, now in play.follow(now) }
        .onChange(of: shown) { _, now in if !now { heard = false } }
        .onDisappear { heard = false; play.follow(nil) }
    }
}

@MainActor @Observable
private final class MoviePlay {
    struct Wish: Equatable {
        let file: URL
        let heard: Bool
    }

    private(set) var player: AVPlayer?
    private(set) var failure: String?
    private(set) var at = 0.0
    @ObservationIgnored private var ticks: Any?
    @ObservationIgnored private var wish: Wish?
    @ObservationIgnored private var left: (file: URL, at: CMTime)?

    func follow(_ now: Wish?, tracking: Bool = false) {
        guard now != wish else { return }
        if let player, let wish, wish.file != now?.file {
            left = (wish.file, player.currentTime())
            if let ticks { player.removeTimeObserver(ticks) }
            ticks = nil
            player.pause()
            player.replaceCurrentItem(with: nil)
            self.player = nil
        }
        let wasHeard = wish?.heard == true
        wish = now
        if wasHeard != (now?.heard == true) || now != nil { MovieSound.set(heard: now?.heard, wasHeard: wasHeard) }
        guard let now else { return }
        failure = nil
        let player = player ?? opened(now.file, tracking: tracking)
        player.isMuted = !now.heard
        player.preventsDisplaySleepDuringVideoPlayback = now.heard
        player.play()
    }

    func again() {
        player?.seek(to: .zero)
        player?.play()
    }

    func over() {
        follow(nil)
        left = nil
        at = 0
    }

    func failed() {
        failure = player?.currentItem?.error?.localizedDescription ?? "This can\u{2019}t be played here."
    }

    private func opened(_ file: URL, tracking: Bool) -> AVPlayer {
        let made = AVPlayer(playerItem: AVPlayerItem(url: file))
        made.actionAtItemEnd = .none
        if tracking {
            ticks = made.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self, id = ObjectIdentifier(made)] time in
                MainActor.assumeIsolated { if let player = self?.player, ObjectIdentifier(player) == id { self?.at = time.seconds } }
            }
        }
        if let left, left.file == file { made.seek(to: left.at) }
        player = made
        return made
    }
}

@MainActor
public enum MovieSound {
    public static func set(heard: Bool?, wasHeard: Bool) {
#if os(iOS)
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playAndRecord else { return }
        if heard == true {
            try? session.setCategory(.playback, mode: .moviePlayback)
        } else if wasHeard {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(.ambient)
        } else if session.category == .soloAmbient {
            try? session.setCategory(.ambient)
        }
#endif
    }
}

#if os(macOS)
private struct MovieScreen: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> Screen { Screen() }
    func updateNSView(_ view: Screen, context: Context) { if view.film.player !== player { view.film.player = player } }
    static func dismantleNSView(_ view: Screen, coordinator: ()) { view.film.player = nil }

    final class Screen: NSView {
        let film = AVPlayerLayer()

        init() {
            super.init(frame: .zero)
            layer = film
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#else
private struct MovieScreen: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> Screen { Screen() }
    func updateUIView(_ view: Screen, context: Context) { if view.film?.player !== player { view.film?.player = player } }
    static func dismantleUIView(_ view: Screen, coordinator: ()) { view.film?.player = nil }

    final class Screen: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var film: AVPlayerLayer? { layer as? AVPlayerLayer }
    }
}
#endif
