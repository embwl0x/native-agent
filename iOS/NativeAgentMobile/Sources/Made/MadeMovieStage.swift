import AVFoundation
import AVKit
import CoreMedia
import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `MadeMovieStage.swift` | A made movie filling the phone with the system's own controls: an area of the moment it stands at held by a press and a drag, which stops it there; the same cut reopens standing at that moment with the area drawn, which goes as soon as it plays on |

struct MadeMovieStage: UIViewControllerRepresentable {
    let file: URL
    let holding: SpotHolding?

    func makeCoordinator() -> MovieHold { MovieHold(file, at: holding?.spot?.at) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let screen = AVPlayerViewController()
        context.coordinator.stand(on: screen)
        return screen
    }

    func updateUIViewController(_ screen: AVPlayerViewController, context: Context) { context.coordinator.grip?.take(holding) }

    static func dismantleUIViewController(_ screen: AVPlayerViewController, coordinator: MovieHold) {
        coordinator.end()
        screen.player = nil
    }
}

@MainActor
final class MovieHold {
    private final class Canvas: UIView {
        var laid: () -> Void = {}

        override func layoutSubviews() {
            super.layoutSubviews()
            laid()
        }
    }

    private(set) var grip: SpotHold?
    private let film: AVPlayer
    private var watching: [NSKeyValueObservation] = []

    init(_ file: URL, at moment: Double?) {
        film = AVPlayer(url: file)
        if let moment { film.seek(to: CMTime(seconds: moment, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
    }

    func stand(on screen: AVPlayerViewController) {
        MovieSound.set(heard: true, wasHeard: false)
        screen.player = film
        screen.loadViewIfNeeded()
        screen.view.backgroundColor = .clear
        guard let overlay = screen.contentOverlayView else { return }
        let canvas = Canvas(frame: overlay.bounds)
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvas.isUserInteractionEnabled = false
        overlay.addSubview(canvas)
        let grip = SpotHold(on: screen.view, canvas: canvas)
        grip.room = { [weak screen] in screen?.videoBounds ?? .zero }
        grip.moment = { [film] in max(0, film.currentTime().seconds) }
        grip.begins = { [film] in film.pause() }
        canvas.laid = { [weak grip] in grip?.redraw() }
        self.grip = grip
        watching = [
            screen.observe(\.isReadyForDisplay) { [weak self] _, _ in Task { @MainActor [weak self] in self?.grip?.redraw() } },
            film.observe(\.timeControlStatus) { [weak self] _, _ in
                Task { @MainActor [weak self] in if self?.film.timeControlStatus == .playing { self?.grip?.letGo() } }
            },
        ]
    }

    func end() {
        watching = []
        film.pause()
        MovieSound.set(heard: false, wasHeard: true)
    }
}
