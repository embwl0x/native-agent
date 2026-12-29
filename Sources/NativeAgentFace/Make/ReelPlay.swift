import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import NativeAgentShared
import Observation
import UniformTypeIdentifiers
// Blueprint: | `ReelPlay.swift` | `ReelPlay`: a film of places as it plays in the window: one player for as long as it stands; a change to the film takes the place of what plays at the same moment of the same place, playing on if it was; where it is now and in which place; the picture of each place and the wave of each sound, read again only when that one changed; and why it can't play |

@MainActor @Observable
final class ReelPlay {
    struct Wave {
        let image: CGImage
        let seconds: Double
    }

    private struct Look: Equatable {
        let words: String
        let take: String?
        let begins: Double
        let at: Double
        let note: String?
        let size: CGSize
    }

    let player = AVPlayer()
    private(set) var film: ReelFilm?
    private(set) var version: String?
    private(set) var issue: String?
    private(set) var now = 0.0
    private(set) var place: String?
    private(set) var pictures: [String: CGImage] = [:]
    private var waves: [String: Wave] = [:]
    @ObservationIgnored private var takes: ReelTakes?
    @ObservationIgnored private var looks: [String: Look] = [:]
    @ObservationIgnored private var ticks: Any?

    func shows(_ arrival: MakeArrival<Reel>, takes: ReelTakes) -> Bool {
        version == arrival.version && film?.reel == arrival.document && self.takes?.stamps == takes.stamps
    }

    var isPlaying: Bool { player.timeControlStatus != .paused }

    func show(_ reel: Reel, _ takes: ReelTakes, version: String, from start: Double?) async {
        do {
            let film = try await ReelFilm.made(reel, takes: takes.files)
            try Task.checkCancellation()
            let plays = isPlaying && start == nil, at = start ?? (self.film == nil ? now : moment(in: film))
            player.replaceCurrentItem(with: film.item())
            self.film = film
            self.version = version
            self.takes = takes
            issue = nil
            go(to: at)
            if plays { player.play() }
        } catch is CancellationError { return } catch {
            guard !Task.isCancelled else { return }
            player.replaceCurrentItem(with: nil)
            film = nil
            issue = error.localizedDescription
            return
        }
        await look()
    }

    func play(from moment: Double) {
        go(to: moment)
        player.play()
    }

    func end() {
        listen(false)
        player.pause()
        player.replaceCurrentItem(with: nil)
        film = nil
        takes = nil
    }

    func wave(of sound: Reel.Sound) -> Wave? {
        (sound.take?.address).flatMap { takes?.stamps[$0] }.flatMap { waves[$0] }
    }

    private func moment(in next: ReelFilm) -> Double {
        let at = max(0, player.currentTime().seconds)
        guard let was = film?.place(at: at), let same = next.places.first(where: { $0.id == was.id }) else { return at }
        return same.at + min(at - was.at, same.seconds)
    }

    private func go(to moment: Double) {
        let at = min(max(0, moment), max(0, (film?.seconds ?? 0) - 0.05))
        player.seek(to: CMTime(seconds: at, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        stands(at: at)
    }

    private func stands(at moment: Double) {
        guard moment.isFinite else { return }
        if now != moment { now = moment }
        let place = film?.place(at: moment)?.id
        if self.place != place { self.place = place }
    }

    func listen(_ drawing: Bool) {
        guard drawing else {
            if let ticks { player.removeTimeObserver(ticks) }
            ticks = nil
            return
        }
        guard ticks == nil else { return }
        stands(at: player.currentTime().seconds)
        ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.stands(at: time.seconds) }
        }
    }

    private func look() async {
        guard let film, let takes else { return }
        for place in film.places {
            let look = Look(words: place.words, take: place.take.map { takes.stamps[$0.address] ?? $0.address }, begins: place.begins,
                            at: min(0.5, place.seconds / 2), note: film.notes[place.id], size: film.size)
            guard looks[place.id] != look else { continue }
            let picture = try? await film.pictures(at: [place.at + look.at], side: 360).first
            guard !Task.isCancelled else { return }
            (pictures[place.id], looks[place.id]) = (picture, look)
        }
        for address in Set(film.reel.sounds.compactMap { $0.take?.address }) {
            guard let file = takes.files[address], let stamp = takes.stamps[address], waves[stamp] == nil,
                  UTType(filenameExtension: file.pathExtension)?.conforms(to: .audio) == true else { continue }
            let seen = try? await Sight.look(file, side: 1920)
            guard !Task.isCancelled else { return }
            if let seen, let seconds = seen.shape.seconds { waves[stamp] = Wave(image: seen.image, seconds: seconds) }
        }
    }
}
