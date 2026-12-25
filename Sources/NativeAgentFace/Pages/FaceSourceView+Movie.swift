import AVKit
import AppKit
import Combine
import CoreMedia
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `FaceSourceView+Movie.swift` | A view's movie (`FaceSourcePlay`, held by `FaceSourcePages`): one player for its admitted file (through its grant) or address (no cookies), muted unless the user turns its sound up, looping on loop, its controls quiet until the pointer is over it (none on controls:false), playing by itself only while muted, its window shows it and Reduce Motion is off, paused whenever it is not seen (its window covered, the block scrolled away, or no host has it) and playing on from there when it shows again if it was, and a play it started itself paused when Reduce Motion turns on; its poster over it until it first plays; a movie with no length, a load that fails or an item that fails while playing said in place; its looper stopped before its queue is emptied |

struct FaceSourceMovie: View {
    let spot: FaceSourceSpot
    let view: PartFace.Viewport
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        FaceSourceHeld(spot: spot, make: { FaceSourcePlay(spot.seen, view) }) { play in
            if let failure = play.failure {
                FaceSourceState(title: spot.seen.name, detail: failure)
            } else {
                Rectangle().fill(.foreground.opacity(play.player == nil ? 0.06 : 0))
                FaceSourceStand(thing: play, spot: spot)
                if let player = play.player {
                    Color.clear.allowsHitTesting(false)
                        .onReceive(player.publisher(for: \.timeControlStatus)) { if $0 == .playing { play.began() } }
                        .onReceive(player.publisher(for: \.currentItem?.status)) { if $0 == .failed { play.failed() } }
                        .onChange(of: reduceMotion) { play.stills(reduceMotion) }
                }
                if !play.played, let poster = view.posterSeen, poster.refused == nil {
                    FaceSourceStill(seen: poster, cover: true, shown: spot.shown).allowsHitTesting(false)
                }
            }
        }
    }
}

@MainActor @Observable
final class FaceSourcePlay: FaceSourceThing {
    private(set) var player: AVQueuePlayer?
    private(set) var failure: String?
    private(set) var played = false
    @ObservationIgnored let source: String?
    @ObservationIgnored private let screen = AVPlayerView()
    @ObservationIgnored private let name: String
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var looper: AVPlayerLooper?
    @ObservationIgnored private var opened: FaceResourceAccess.Opened?
    @ObservationIgnored private var shown = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var resume = false

    var view: NSView { screen }
    var inUse: Bool { resume && !started }

    init(_ seen: PartFace.Seen, _ view: PartFace.Viewport) {
        (source, name) = (seen.url, seen.name)
        screen.controlsStyle = view.controls ?? true ? .floating : .none
        screen.videoGravity = view.fit == "cover" ? .resizeAspectFill : .resizeAspect
        screen.allowsPictureInPicturePlayback = false
        screen.isHidden = true
        loading = Task { [weak self] in await self?.load(seen, muted: view.muted ?? true, loops: view.loop == true) }
    }

    func show(_ shown: Bool) {
        guard shown != self.shown else { return }
        self.shown = shown
        guard let player else { return }
        if shown { return play(player) }
        resume = player.timeControlStatus != .paused
        player.pause()
    }

    func began() { played = true }

    func failed() { failure = "\(name) stopped: " + (player?.currentItem?.error?.localizedDescription ?? "it could not be played") }

    func stills(_ still: Bool) {
        if still, started {
            player?.pause()
            resume = false
        }
        started = false
    }

    func end() {
        loading?.cancel()
        looper?.disableLooping()
        looper = nil
        player?.pause()
        player?.removeAllItems()
        player = nil
        screen.player = nil
        if let opened, opened.scoped { opened.url.stopAccessingSecurityScopedResource() }
        opened = nil
    }

    private func play(_ player: AVQueuePlayer) {
        let begins = !resume && !played && player.isMuted && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if begins { started = true }
        if resume || begins { player.play() }
        resume = false
    }

    private func load(_ seen: PartFace.Seen, muted: Bool, loops: Bool) async {
        let url: URL
        if let address = seen.url, let remote = URL(string: address) {
            url = remote
        } else if let grant = seen.grant {
            do {
                let made = try await FaceResourceAccess.resolve(grant)
                guard !Task.isCancelled else {
                    if made.scoped { made.url.stopAccessingSecurityScopedResource() }
                    return
                }
                opened = made
                url = made.url
            } catch { failure = error.localizedDescription; return }
        } else {
            failure = "I was given no movie to play."
            return
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
        let length: CMTime
        do {
            let (playable, duration) = try await asset.load(.isPlayable, .duration)
            guard playable else { failure = "\(name) is no movie I can play."; return }
            length = duration
        } catch {
            if !Task.isCancelled { failure = "I couldn't load \(name): \(error.localizedDescription)" }
            return
        }
        guard !Task.isCancelled else { return }
        guard length.isNumeric, length.seconds > 0 else { failure = "\(name) has nothing to play."; return }
        let item = AVPlayerItem(asset: asset)
        let made = AVQueuePlayer()
        made.isMuted = muted
        made.actionAtItemEnd = .pause
        if loops { looper = AVPlayerLooper(player: made, templateItem: item) } else { made.insert(item, after: nil) }
        player = made
        screen.player = made
        screen.isHidden = false
        if shown { play(made) }
    }
}
