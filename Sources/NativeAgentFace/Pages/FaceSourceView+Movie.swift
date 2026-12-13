import AVKit
import AppKit
import Combine
import CoreMedia
import NativeAgentShared
import SwiftUI
// Blueprint: | `FaceSourceView+Movie.swift` | A view's movie: one player for its admitted file (through its grant) or address (no cookies), muted unless the user turns its sound up, looping on loop, its controls quiet until the pointer is over it (none on controls:false), playing by itself only while muted, its window shows it and Reduce Motion is off, paused whenever it is not seen (its window covered, the block scrolled away, or it leaves) and playing on when it shows again if it was, and a play it started itself paused when Reduce Motion turns on; its poster over it until it first plays; a movie with no length, a load that fails or an item that fails while playing said in place and noted for the agent's pane.read; its looper stopped before its queue is emptied |

struct FaceSourceMovie: View {
    let seen: PartFace.Seen
    let view: PartFace.Viewport
    let shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var opened: FaceResourceAccess.Opened?
    @State private var played = false
    @State private var started = false
    @State private var resume = false
    @State private var failure: String?

    var body: some View {
        ZStack {
            if let failure {
                FaceSourceState(title: seen.name, detail: failure)
            } else if let player {
                FaceSourcePlayer(player: player, controls: view.controls ?? true, cover: view.fit == "cover")
                    .onReceive(player.publisher(for: \.timeControlStatus)) { if $0 == .playing { played = true } }
                    .onReceive(player.publisher(for: \.currentItem?.status)) { status in
                        if status == .failed {
                            failure = "\(seen.name) stopped: " + (player.currentItem?.error?.localizedDescription ?? "it could not be played")
                        }
                    }
                    .onChange(of: shown, initial: true) {
                        if shown {
                            if resume || (!played && !reduceMotion && player.isMuted) {
                                started = !resume
                                player.play()
                            }
                            resume = false
                        } else {
                            resume = player.timeControlStatus == .playing
                            player.pause()
                        }
                    }
                    .onChange(of: reduceMotion) {
                        if reduceMotion, started { player.pause() }
                        started = false
                    }
            } else {
                Rectangle().fill(.foreground.opacity(0.06))
            }
            if !played, failure == nil, let poster = view.posterSeen, poster.refused == nil {
                FaceSourceStill(seen: poster, cover: true, shown: shown).allowsHitTesting(false)
            }
        }
        .onChange(of: failure, initial: true) { FaceSourcePages.note(seen, failure) }
        .task { await load() }
        .onDisappear(perform: release)
    }

    private func release() {
        looper?.disableLooping()
        looper = nil
        player?.pause()
        player?.removeAllItems()
        player = nil
        if let opened, opened.scoped { opened.url.stopAccessingSecurityScopedResource() }
        opened = nil
        FaceSourcePages.note(seen, nil)
    }

    private func load() async {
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
            guard playable else { failure = "\(seen.name) is no movie I can play."; return }
            length = duration
        } catch {
            failure = "I couldn't load \(seen.name): \(error.localizedDescription)"
            return
        }
        guard !Task.isCancelled else { return }
        guard length.isNumeric, length.seconds > 0 else { failure = "\(seen.name) has nothing to play."; return }
        let item = AVPlayerItem(asset: asset)
        let made = AVQueuePlayer()
        made.isMuted = view.muted ?? true
        made.actionAtItemEnd = .pause
        if view.loop == true { looper = AVPlayerLooper(player: made, templateItem: item) } else { made.insert(item, after: nil) }
        player = made
    }
}

private struct FaceSourcePlayer: NSViewRepresentable {
    let player: AVQueuePlayer
    let controls: Bool
    let cover: Bool

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = controls ? .floating : .none
        view.videoGravity = cover ? .resizeAspectFill : .resizeAspect
        view.allowsPictureInPicturePlayback = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
        view.controlsStyle = controls ? .floating : .none
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}
