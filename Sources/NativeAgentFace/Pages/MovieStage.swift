import AppKit
import AVFoundation
import AVKit
import CoreMedia
import NativeAgentShared
import SwiftUI
// Blueprint: | `MovieStage.swift` | `MovieStage`: the one place a movie is watched or a sound is heard whole (Look, a made piece, a film of places by the player that plays it), a sound as its wave with a line where it stands: the system's own controls, dragged out as its file, and an area of the moment it stands at held by a press above the controls and a drag, which stops it there; the same cut reopened with that area stands at that moment with the area drawn, which goes as soon as it plays on |

struct MovieStage: NSViewRepresentable {
    let url: URL
    let plays: Bool
    @Environment(\.faceDrawing) private var drawing
    var holding: SpotHolding?
    var film: AVPlayer?
    var leaves: FileDrag.File?
    var ready: @MainActor () -> Void = {}

    func makeNSView(context: Context) -> MovieView {
        let view = MovieView(url, plays: plays && holding?.spot == nil, at: holding?.spot?.at, film: film, leaves: leaves)
        let ready = ready
        Task { ready() }
        return view
    }

    func updateNSView(_ view: MovieView, context: Context) {
        view.leaves = leaves
        view.hold(holding)
        view.followSound(drawing.shown)
    }

    static func dismantleNSView(_ view: MovieView, coordinator: ()) { view.end() }
}

final class MovieView: AVPlayerView {
    private static let controls: CGFloat = 64
    private let url: URL
    fileprivate var leaves: FileDrag.File?
    private let drag = FileDrag()
    private var grip: SpotHold?
    private var pressed: NSPoint?
    private var watching: [NSKeyValueObservation] = []
    private let wave = CALayer()
    private let head = CALayer()
    private var seconds = 0.0
    private var ticks: Any?
    private var reading: Task<Void, Never>?

    init(_ url: URL, plays: Bool, at moment: Double?, film: AVPlayer?, leaves: FileDrag.File?) {
        self.url = url
        self.leaves = leaves
        super.init(frame: .zero)
        controlsStyle = .floating
        videoGravity = .resizeAspect
        let film = film ?? AVPlayer(url: url)
        player = film
        if let moment { film.seek(to: Self.time(moment), toleranceBefore: .zero, toleranceAfter: .zero) }
        let overlay = contentOverlayView ?? self
        overlay.wantsLayer = true
        let grip = SpotHold(on: self, canvas: overlay)
        grip.room = { [weak self, weak overlay] in self.map { overlay?.convert($0.videoBounds, from: $0) ?? $0.videoBounds } ?? .zero }
        grip.moment = { [weak film] in film.map { max(0, $0.currentTime().seconds) } }
        grip.starts = { $0.y > Self.controls }
        grip.begins = { [weak self, weak film] in
            film?.pause()
            self?.pressed = nil
        }
        self.grip = grip
        if ThingShape.Kind(type: url.pathExtension) == .sound { drawWave(on: overlay) }
        watching = [
            observe(\.isReadyForDisplay) { [weak self] _, _ in Task { @MainActor [weak self] in self?.grip?.redraw() } },
            film.observe(\.timeControlStatus) { [weak self] _, _ in
                Task { @MainActor [weak self] in if self?.player?.timeControlStatus == .playing { self?.grip?.letGo() } }
            },
        ]
        if plays { film.play() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    private func drawWave(on overlay: NSView) {
        overlay.layer?.addSublayer(wave)
        wave.contentsGravity = .resizeAspect
        head.backgroundColor = .white
        wave.addSublayer(head)
        grip?.room = { [weak self] in self?.waveRoom ?? .zero }
        grip?.wave = { [weak self] area in self.map { area.minX * $0.seconds } }
        let url = url
        reading = Task { [weak self] in
            guard let drawn = try? await Sight.look(url, side: 1920), !Task.isCancelled, let self else { return }
            seconds = drawn.shape.seconds ?? 0
            wave.contents = drawn.image
            placeWave()
        }
    }

    func followSound(_ drawing: Bool) {
        guard let player else { return }
        if drawing, wave.superlayer != nil, ticks == nil {
            placeHead()
            ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.placeHead() }
            }
        } else if !drawing, let ticks {
            player.removeTimeObserver(ticks)
            self.ticks = nil
        }
    }

    private var waveRoom: CGRect {
        guard let room = contentOverlayView?.bounds, wave.contents != nil else { return .zero }
        return AVMakeRect(aspectRatio: SoundWave.size, insideRect: room.insetBy(dx: 0, dy: Self.controls))
    }

    private func placeWave() {
        guard wave.superlayer != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wave.frame = waveRoom
        CATransaction.commit()
        placeHead()
        grip?.redraw()
    }

    private func placeHead() {
        guard seconds > 0, let player else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        head.frame = CGRect(x: wave.bounds.width * min(1, max(0, player.currentTime().seconds / seconds)), y: 0, width: 1.5, height: wave.bounds.height)
        CATransaction.commit()
    }

    func hold(_ holding: SpotHolding?) {
        if let spot = holding?.spot, spot != grip?.spot, let moment = spot.at, let player, abs(player.currentTime().seconds - moment) > 0.05 {
            player.pause()
            player.seek(to: Self.time(moment), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        grip?.take(holding)
    }

    func end() {
        watching = []
        reading?.cancel()
        followSound(false)
        drag.end()
        player?.pause()
        player = nil
    }

    override func layout() {
        super.layout()
        placeWave()
        grip?.redraw()
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        pressed = event.locationInWindow
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        pressed = nil
        drag.end()
        super.mouseUp(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, hypot(event.locationInWindow.x - pressed.x, event.locationInWindow.y - pressed.y) > 4 else { return }
        let url = url
        drag.moved(event, from: self, frame: wave.superlayer == nil ? videoBounds : waveRoom, picture: nil, file: leaves ?? { url })
    }
}
