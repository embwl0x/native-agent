import AVFoundation
import Foundation
import NativeAgentShared
import Observation
import UIKit
// Blueprint: | `VoiceOutputController.swift` | Completed replies in Talk's phrase queue, on the foreground reading route, from the beginning or the verified place where the voice stopped |

struct ReadingPlace: Codable, Equatable, Sendable {
    let pairing: String
    let session: String

    @MainActor static var here: Self? {
        let store = ChatStore.shared
        guard let pairing = store.currentPairing, let session = store.shownConversation else { return nil }
        return Self(pairing: pairing, session: session)
    }
}

struct ReadingMark: Codable, Sendable {
    let place: ReadingPlace
    let cut: HeardTo
    let position: SpokenPosition
    var pending = true
}

@MainActor @Observable
final class VoiceOutputController {
    var isSpeaking: Bool { token != nil }
    var error: String?
    private(set) var enabled = UserDefaults.standard.bool(forKey: "voiceOutputEnabled") {
        didSet { UserDefaults.standard.set(enabled, forKey: "voiceOutputEnabled") }
    }

    private var token: UUID?
    private(set) var place: ReadingPlace?
    private var playback: TalkPlayback { VoiceLine.shared.playback }

    var canOfferReading: Bool {
        enabled && VoiceLine.shared.phase == .closed && iCloudSyncEngine.shared.voicePreference?.quiet != true
    }

    private var canRead: Bool {
        canOfferReading && UIApplication.shared.applicationState == .active
    }

    func canContinue(_ message: ChatMessage) -> Bool {
        guard !message.isStreaming, let here = ReadingPlace.here, let mark = position(message, here)?.position else { return false }
        let phrases = SpokenReading(message.text).phrases
        return mark.count < phrases.count && mark.matches(phrases)
    }

    private func position(_ message: ChatMessage, _ here: ReadingPlace) -> ReadingMark? {
        let run = message.runId ?? message.id.uuidString
        return ChatStore.shared.readingMarks.first { $0.place == here && $0.cut.answer == run }
    }

    @discardableResult
    func speak(_ message: ChatMessage, requested: Bool = false, continuing: Bool = false) -> Bool {
        guard canRead, !requested || !isSpeaking, let here = ReadingPlace.here, place == nil || place == here else { return false }
        let reading = SpokenReading(message.text), phrases = reading.phrases
        guard !phrases.isEmpty else {
            if requested { error = "I don’t have any words to read aloud in that message." }
            return false
        }
        let mark = continuing ? position(message, here) : nil
        if continuing {
            guard !message.isStreaming, let position = mark?.position, position.count < phrases.count, position.matches(phrases) else {
                error = "I couldn’t match where I stopped. You can read this reply from the beginning."
                return false
            }
        }
        do { _ = try MobileReplyVoice.chosen() }
        catch { self.error = error.localizedDescription; return false }
        error = nil
        if token == nil {
            let id = UUID()
            token = id
            place = here
            playback.hold()
            Task { await prepare(id) }
        }
        playback.read(reading, run: message.runId ?? message.id.uuidString, from: mark?.position.count ?? 0,
                      heard: mark?.cut.words, whole: message.isWhole)
        return true
    }

    private func prepare(_ id: UUID) async {
        guard token == id else { return }
        do {
            try await VoiceLineAudio.shared.beginReading(id)
            guard token == id else { return endReading(id) }
            guard canRead, place == ReadingPlace.here else { return stop() }
            playback.resume()
        } catch {
            if token == id { lostVoice(error) }
        }
    }

    func lostVoice(_ failure: any Error) {
        stop()
        let words = "I couldn’t read this aloud. \(failure.localizedDescription)"
        error = words
        MobileTranscriptController.announce(words)
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        if !on { stop() }
    }

    func stop() {
        guard let token else { return }
        playback.end()
        place = nil
        self.token = nil
        endReading(token)
    }

    private func endReading(_ token: UUID) {
        Task {
            do { try await VoiceLineAudio.shared.endReading(token) }
            catch { NSLog("[VoiceOutputController] audio session deactivate failed: %@", error.localizedDescription) }
        }
    }
}
