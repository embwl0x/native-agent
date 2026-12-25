import Foundation
import NativeAgentShared
import Observation

// Blueprint: | `GlobalHotkeyVoiceTurn.swift` | `GlobalHotkeyVoiceTurn`: each hold is one recording, begun at the press and bound to the conversation it began in, whose turn is prepared with the words as they come (`HeldOpenings`), then handed to normal chat admission or kept there unsent |

@MainActor
public final class GlobalHotkeyVoiceTurn {
    public struct Said {
        public let id = UUID()
        public let words: String
        public let clip: MultimodalAttachment?
        public let session: String
    }

    private final class Hold {
        let capture: VoiceInputCapture
        let session: String
        var preparing: Task<Void, Never>?
        init(capture: VoiceInputCapture, session: String) {
            self.capture = capture
            self.session = session
        }
    }

    private let destination: () -> String
    private let capture: () -> VoiceInputCapture
    private let prepare: (String?, String) async -> Void
    private let send: (Said) async throws -> Void
    private let keepUnsent: (Said, String) async -> Void
    private let report: (String) -> Void
    private var hold: Hold?
    private var delivery: Task<Void, Never>?

    public init(
        destination: @escaping () -> String,
        capture: @escaping () -> VoiceInputCapture,
        prepare: @escaping (String?, String) async -> Void,
        send: @escaping (Said) async throws -> Void,
        keepUnsent: @escaping (Said, String) async -> Void,
        report: @escaping (String) -> Void
    ) {
        self.destination = destination
        self.capture = capture
        self.prepare = prepare
        self.send = send
        self.keepUnsent = keepUnsent
        self.report = report
    }

    public func beginVoiceTurn() {
        guard hold == nil else { return }
        let session = destination()
        guard !session.isEmpty else { return report("Choose a conversation before talking. Nothing was sent.") }
        let hold = Hold(capture: capture(), session: session)
        self.hold = hold
        hold.capture.onYield = { [weak self, weak hold] in
            guard let self, let hold, self.hold === hold else { return }
            self.endVoiceTurn()
        }
        if VoiceInputCapture.isPermitted { return listen(hold) }
        Task {
            let permission = await hold.capture.requestPermission()
            guard self.hold === hold else { return }
            if let message = permission.errorMessage {
                self.hold = nil
                return report(message)
            }
            listen(hold)
        }
    }

    private func listen(_ hold: Hold) {
        hold.capture.startListening()
        guard hold.capture.isListening else {
            self.hold = nil
            return report(hold.capture.errorMessage ?? "Voice capture could not start.")
        }
        hold.preparing = Task { [capture = hold.capture, session = hold.session] in
            for await words in Observations({ capture.transcript }) {
                guard !Task.isCancelled else { return }
                await prepare(words, session)
            }
        }
    }

    public func endVoiceTurn() {
        guard let hold else { return }
        self.hold = nil
        guard hold.capture.isListening || hold.capture.errorMessage != nil else {
            hold.capture.discardListening()
            return report("You let go while macOS was asking about the microphone, so nothing was recorded. Hold the key again to talk.")
        }
        let earlier = delivery
        let released = ContinuousClock.now
        delivery = Task {
            let result = await hold.capture.stopListeningResult(releasedAt: released)
            hold.preparing?.cancel()
            await hold.preparing?.value
            await earlier?.value
            await deliver(hold, result)
        }
    }

    public func cancelVoiceTurn() {
        guard let hold else { return }
        self.hold = nil
        hold.capture.discardListening()
        hold.preparing?.cancel()
        Task {
            await hold.preparing?.value
            await prepare(nil, hold.session)
        }
    }

    private func deliver(_ hold: Hold, _ result: VoiceInputStopResult) async {
        let said = Said(words: hold.capture.transcript.trimmingCharacters(in: .whitespacesAndNewlines),
                        clip: hold.capture.attachment, session: hold.session)
        let isFinal = if case .final = result { true } else { false }
        if !isFinal || said.words.isEmpty { await prepare(nil, hold.session) }
        switch result {
        case .partial: return
        case .final:
            guard !said.words.isEmpty else { return report("No words were heard. Nothing was sent.") }
            do { try await send(said) }
            catch { await keep(said, because: error.localizedDescription) }
        case .failed(let message):
            guard !said.words.isEmpty else { return report(message) }
            await keep(said, because: message)
        }
    }

    private func keep(_ said: Said, because reason: String) async {
        await keepUnsent(said, reason)
        report("Your words were not sent and are waiting in their conversation. \(reason)")
    }
}
