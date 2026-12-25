import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `VoiceOutputController.swift` | One reading at a time in the voice the user's settings choose, whole or as its answer grows, a sentence at a time (`TalkPlayback`): silent while the microphone is open, taken up again after a press without words, ended at once by words, Stop or Quiet, and told to who asked when it was heard to its end |

@Observable
@MainActor
public final class VoiceOutputController {
    public enum Progress: Sendable { case following, playable, began, closed }
    public enum Microphone: Sendable { case opened, words, closed }

    public private(set) var speechOwnerID: String?
    private var errorMessage: String?
    private var errorOwnerID: String?

    @ObservationIgnored private var playback = TalkPlayback()
    @ObservationIgnored private var growing: String?
    @ObservationIgnored private var hasSounded = false
    @ObservationIgnored private var wasCut = false
    @ObservationIgnored private var progress: @MainActor (Progress) -> Void = { _ in }
    @ObservationIgnored private var onHeard: @MainActor () -> Void = {}
    @ObservationIgnored private var opening: ScopedWaiter?
    @ObservationIgnored private var reading: Task<Void, Never>?
    private let failureMessage: @Sendable (any Error, String) -> String
    private let failureCause: @Sendable (any Error, String) -> String

    public init(
        failureMessage: @escaping @Sendable (any Error, String) -> String,
        failureCause: @escaping @Sendable (any Error, String) -> String
    ) {
        self.failureMessage = failureMessage
        self.failureCause = failureCause
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isSpeaking || self.growing != nil, VoicePreference.quiet() else { return }
                self.stop()
            }
        }
    }

    public var isSpeaking: Bool { speechOwnerID != nil }

    public func isSpeaking(ownerID: String) -> Bool { speechOwnerID == ownerID }

    public func failure(ownerID: String) -> String? { errorOwnerID == ownerID ? errorMessage : nil }

    public func untilSounding(ownerID: String) async {
        guard isSpeaking(ownerID: ownerID) else { return }
        await opening?.park()
    }

    public func speak(
        ownerID: String,
        answer: String? = nil,
        dataRoot: URL,
        onCut: @escaping @MainActor (HeardTo) -> Void = { _ in },
        onHeard: @escaping @MainActor () -> Void = {},
        policy: @escaping @MainActor () async throws -> TrustPolicy,
        text: @escaping @MainActor () async throws -> String
    ) {
        replace()
        guard !VoicePreference.quiet() else { return report("Quiet mode is on, so nothing was read aloud.", owner: ownerID) }
        guard !MicrophoneFloor.shared.isHeld else { return report("The microphone is open, so nothing was read aloud.", owner: ownerID) }
        let playback = begin(ownerID, onCut: onCut, onHeard: onHeard)
        reading = Task {
            let words: String
            do { words = try await text() }
            catch { return close(playback, failure: "Couldn't read that aloud. \(failureCause(error, "read that message"))") }
            guard self.playback === playback, !Task.isCancelled else { return }
            _ = playback.receive(run: answer ?? ownerID, text: words, finished: true)
            guard !playback.isIdle else { return close(playback) }
            await chooseVoice(for: playback, dataRoot: dataRoot, policy: policy)
        }
    }

    public func follow(
        ownerID: String,
        dataRoot: URL,
        onCut: @escaping @MainActor (HeardTo) -> Void,
        onHeard: @escaping @MainActor () -> Void,
        progress: @escaping @MainActor (Progress) -> Void,
        policy: @escaping @MainActor () async throws -> TrustPolicy
    ) {
        replace()
        let playback = begin(ownerID, onCut: onCut, onHeard: onHeard)
        self.progress = progress
        progress(.following)
        playback.onPlayable = { _ in progress(.playable) }
        growing = ownerID
        if MicrophoneFloor.shared.isHeld { playback.hold() }
        reading = Task { await chooseVoice(for: playback, dataRoot: dataRoot, policy: policy) }
    }

    public func isFollowing(ownerID: String) -> Bool { growing == ownerID }

    public func grow(ownerID: String, answer: String, text: String, kept: String?, finished: Bool) {
        guard growing == ownerID else { return }
        let boundary = kept.map { SpokenBoundary(stream: text, kept: $0) }
        guard playback.receive(run: answer, text: text, kept: boundary, finished: finished) else {
            return close(playback, failure: "The answer changed after I began saying it. Its final words are in the conversation.")
        }
        if finished { growing = nil }
        if !playback.isIdle { speechOwnerID = ownerID }
        else if finished { finish(playback) }
    }

    public func takeUp(ownerID: String) {
        if growing == ownerID { playback.reopen() }
    }

    public func stop() { close(playback) }

    public func microphone(_ change: Microphone) {
        switch change {
        case .opened: playback.hold()
        case .words:
            progress(.closed)
            wasCut = true
            playback.retire()
            if growing == nil { close(playback) }
            speechOwnerID = nil
            opening?.resume()
            opening = nil
            if MicrophoneFloor.shared.isHeld { playback.hold() }
        case .closed:
            if !MicrophoneFloor.shared.isHeld { playback.resume() }
        }
    }

    private func replace() {
        playback.onCut = { _, _ in }
        close(playback)
        errorMessage = nil
        errorOwnerID = nil
    }

    private func begin(_ ownerID: String, onCut: @escaping @MainActor (HeardTo) -> Void,
                       onHeard: @escaping @MainActor () -> Void) -> TalkPlayback {
        let playback = TalkPlayback()
        playback.onCut = { cut, _ in onCut(cut) }
        playback.onFirstSound = { [weak self, weak playback] _ in
            guard let self, self.playback === playback else { return }
            progress(.began)
            hasSounded = true
            opening?.resume()
            opening = nil
        }
        playback.onVoiceLost = { [weak self, weak playback] error in
            guard let self, let playback else { return }
            close(playback, failure: message(for: error))
        }
        playback.onDone = { [weak self, weak playback] in
            guard let self, let playback, !playback.isGrowing else { return }
            finish(playback)
        }
        self.playback = playback
        self.onHeard = onHeard
        speechOwnerID = ownerID
        hasSounded = false
        wasCut = false
        opening = ScopedWaiter()
        return playback
    }

    private func finish(_ playback: TalkPlayback) {
        let wasHeard = self.playback === playback && hasSounded && !wasCut, tell = onHeard
        close(playback)
        if wasHeard { tell() }
    }

    private func close(_ playback: TalkPlayback, failure: String? = nil) {
        guard self.playback === playback else { return }
        let owner = speechOwnerID ?? growing
        progress(.closed)
        progress = { _ in }
        reading?.cancel()
        reading = nil
        growing = nil
        speechOwnerID = nil
        self.playback = TalkPlayback()
        playback.end()
        opening?.resume()
        opening = nil
        if let failure { report(failure, owner: owner) }
    }

    private func report(_ message: String, owner: String?) {
        errorMessage = message
        errorOwnerID = owner
    }

    private func chooseVoice(for playback: TalkPlayback, dataRoot: URL, policy: @MainActor () async throws -> TrustPolicy) async {
        let route: VoiceOutputModeResolution
        do { route = VoiceOutputModeSelection.resolve(for: try await policy()) }
        catch {
            return close(playback, failure: "Couldn't read the voice settings, so nothing was read aloud. \(failureCause(error, "read the voice policy"))")
        }
        guard self.playback === playback, !Task.isCancelled else { return }
        VoicePreference.separateSharedName(readsWithCloud: route == .openAI)
        switch route {
        case .localConfigured:
            let voices = ReadingVoice()
            playback.use(SystemPhraseSpeaker(voice: { try voices.voice(for: $0) }))
        case .openAI: playback.use(CloudPhraseSpeaker(dataRoot: dataRoot))
        }
    }

    private func message(for error: any Error) -> String {
        let reach = hasSounded ? "The rest was not read aloud." : "Nothing was read aloud."
        switch error {
        case let error as ReadingVoice.Missing: return error.localizedDescription
        case is CloudPhraseSpeaker.Unplayable: return "\(error.localizedDescription) \(reach)"
        case let failure as MultimodalTTSError: return "\(failure.localizedDescription) \(reach)"
        default: return failureMessage(error, hasSounded ? "read the rest of that aloud" : "read that aloud")
        }
    }
}
