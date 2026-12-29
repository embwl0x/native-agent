import Foundation
import NativeAgentCore
import NativeAgentShared
import Observation
import ProviderRouting
import PersistenceCore
import SenseCore
// Blueprint: | `ReadAloud.swift` | What this Mac reads aloud, each reading held by its operation from the first moment and shown to the window: an answer as it grows, once, in the conversation the user has open and only when they asked for it, taken up again when their words join its turn, or one message they chose; and where they cut in, held for their next words and resumed only by the saved answer to that question; one heard to its end is known (`ForPerson`) |

@MainActor
public final class ReadAloud {
    enum Interruption: TurnPart { static let unset: TalkPlayback.Pause? = nil }

    @MainActor
    final class Timing: TurnPart {
        nonisolated static let unset: Timing? = nil
        private let turnID: String
        private let session: String?
        private var exchange: SpokenExchange
        private var following = false
        private var reported = false

        init?(turn: Turn, exchange: SpokenExchange?) {
            guard turn.answerIsHeard, let exchange else { return nil }
            turnID = turn.id
            session = turn.session
            self.exchange = exchange
        }

        func received(_ text: String) {
            if exchange.reply == nil, text.contains(where: { !$0.isWhitespace }) { exchange.reply = .now }
        }

        func heard(_ step: VoiceOutputController.Progress) {
            guard !reported else { return }
            switch step {
            case .following: following = true
            case .playable: if exchange.playable == nil { exchange.playable = .now }
            case .began:
                exchange.sound = .now
                finish()
            case .closed: finish()
            }
        }

        func endedTurn() {
            if !following { finish() }
        }

        private func finish() {
            guard !reported else { return }
            reported = true
            let ms = exchange.milliseconds.mapValues { JSONValue.double($0) }
            TurnTraceBus.fire(TurnTraceEvent(turnId: turnID, kind: "mac.talk", sessionId: session, surface: "chat",
                payload: .object(["ms": .object(ms)]), turn: nil))
        }
    }

    private struct Answer {
        let id: String
        let session: String
        let operation: UUID
        var owner: String { operation.uuidString }
        var face: VoiceFace {
            VoiceFace(operation: operation, session: session, message: id, phase: .speaking, text: nil, attachment: nil, state: .ready)
        }
    }

    private let engine: NativeAgentEngine
    private var begun: Set<String> = []
    private var answer: Answer?
    private weak var pending: TalkPlayback.Pause?
    private var cutShort: [String: HeardTo] = [:]
    private var speech: Task<Void, Never>?
    private var operation: UUID?
    private var automatic: String?
    private var preference: NotificationCenter.ObservationToken?
    private var voice: VoiceOutputController { .sharedMessagePlayback }

    init(engine: NativeAgentEngine) {
        self.engine = engine
        preference = NotificationCenter.default.addObserver(for: SettingsActions.TrustVoicePreferenceDidChange.self) { [weak self] _ in
            self?.preferenceChanged()
        }
    }

    private func preferenceChanged() {
        guard !UserDefaults.standard.bool(forKey: "voiceAutoRead") || VoicePreference.quiet() else { return }
        leavingConversation()
    }

    func isOn(in session: String) -> Bool {
        UserDefaults.standard.bool(forKey: "voiceAutoRead") && !VoicePreference.quiet() && session == engine.selectedConversationID
    }

    func grow(_ id: String, in session: String, text: String, kept: String? = nil, finished: Bool = false, timing: Timing? = nil, returning pause: TalkPlayback.Pause? = nil) {
        timing?.received(text)
        if answer?.id != id {
            guard !text.isEmpty || kept?.isEmpty == false, isOn(in: session), begun.insert(id).inserted else { return }
            begin(Answer(id: id, session: session, operation: UUID()), timing: timing)
        }
        guard let answer else { return }
        voice.grow(ownerID: answer.owner, answer: id, text: text, kept: kept, finished: finished, returning: pause)
        if voice.isSpeaking(ownerID: answer.owner), speech == nil { watch(answer.face, tellsFailure: true) }
        if finished { self.answer = nil }
    }

    func completed(_ reply: ChatResponse, in session: String) {
        let text = ChatResponse.answerOnly(reply.output, workingCommentaryCharacters: reply.workingCommentaryCharacters)
        guard !text.isEmpty, isOn(in: session) else { return }
        Task { [engine] in
            do {
                let messages = try await engine.transcripts.savedMessages(in: session) { $0.savedRunID == reply.runId }
                guard let saved = messages.last(where: { $0.role == "assistant" }) else { return }
                grow(saved.id, in: session, text: text, finished: true)
            } catch { SystemToastCenter.shared.push(info: error.localizedDescription) }
        }
    }

    func ended(_ id: String) {
        guard let answer, answer.id == id else { return }
        self.answer = nil
        if voice.isFollowing(ownerID: answer.owner) { voice.stop() }
    }

    func wordsJoined(in session: String) {
        if let answer, answer.session == session { voice.takeUp(ownerID: answer.owner) }
    }

    func heardTo(in session: String) -> HeardTo? { cutShort[session] }

    func leavingConversation() {
        answer = nil
        _ = interruption(nil, clip: nil)
        if let automatic, voice.isSpeaking(ownerID: automatic) || voice.isFollowing(ownerID: automatic) { voice.stop() }
    }

    func interruption(_ cut: HeardTo?, clip: String?) -> TalkPlayback.Pause? {
        let pause = voice.takeInterruption(clip: clip, cut: cut)
        pending = pause
        return pause
    }

    func resuming(_ turn: Turn, after reply: String, id: String, in session: String) async -> TalkPlayback.Pause? {
        guard let pause = turn[Interruption.self], pause === pending, let question = turn.rows.pinnedUserMessageID,
              isOn(in: session), !Task.isCancelled else { return nil }
        defer { if pending === pause { pending = nil } }
        do {
            let rows = try await engine.transcripts.savedMessages(in: session) {
                $0.savedMessageID == id || $0.savedMessageID == pause.cut.answer
            }
            guard let saved = rows.first(where: { $0.id == id }), let choice = saved.metadata?.readOn,
                  choice.question == question, choice.answer == pause.cut.answer, choice.matches(reply), saved.content == reply else { return nil }
            guard let source = rows.first(where: { $0.id == choice.answer }), source.metadata?.terminalState == "completed",
                  pause.matches(source.content) else {
                SystemToastCenter.shared.push(info: "I couldn’t match where I stopped reading.")
                return nil
            }
            return pending === pause && isOn(in: session) && !Task.isCancelled ? pause : nil
        } catch {
            SystemToastCenter.shared.push(info: "I couldn’t check where I stopped reading. \(error.localizedDescription)")
            return nil
        }
    }

    func told(_ cut: HeardTo, in session: String) {
        if cutShort[session] == cut { cutShort[session] = nil }
    }

    private func begin(_ next: Answer, timing: Timing?) {
        answer = next
        automatic = next.owner
        cutShort[next.session] = nil
        voice.follow(ownerID: next.owner, dataRoot: engine.dataRoot, onCut: { [weak self] in self?.cutShort[next.session] = $0 },
                     onHeard: { [weak self] in self?.heard($0) },
                     progress: { timing?.heard($0) },
                     policy: { [engine] in try await Self.policy(engine) })
        watch(next.face, tellsFailure: true)
    }

    public func speak(_ supplied: String, id: UUID, session: String?, message: String?) async -> VoiceFace {
        pending = nil
        voice.speak(ownerID: id.uuidString, answer: message, dataRoot: engine.dataRoot, onCut: { [weak self] cut in
            guard cut.cutIn, message != nil, let session, !session.hasPrefix("contact:") else { return }
            self?.cutShort[session] = cut
        }, onHeard: { [weak self] answer in
            if message != nil { self?.heard(answer) }
        }, policy: { [engine] in
            try await Self.policy(engine)
        }, text: { [engine] in
            try await Self.words(supplied, message: message, session: session, engine: engine)
        })
        let value = VoiceFace(operation: id, session: session, message: message, phase: .speaking, text: nil, attachment: nil, state: .ready)
        watch(value)
        await voice.untilSounding(ownerID: id.uuidString)
        return reading(value)
    }

    private func heard(_ message: String) {
        let forPerson = ForPerson.at(engine.dataRoot)
        Task {
            do { try await forPerson.know(telling: message, by: .heard, at: Date()) }
            catch { nativeLog("[known] what was read aloud to its end was not kept: %@", error.localizedDescription) }
        }
    }

    public func stop(_ id: UUID) async {
        guard operation == id else { return }
        pending = nil
        operation = nil
        let watch = speech
        speech = nil
        watch?.cancel()
        if voice.isSpeaking(ownerID: id.uuidString) || voice.isFollowing(ownerID: id.uuidString) { voice.stop() }
        await engine.face.remove(.readAloud)
        await watch?.value
    }

    public func close() async {
        pending = nil
        if let operation { await stop(operation) }
    }

    private static func policy(_ engine: NativeAgentEngine) async throws -> TrustPolicy {
        if let policy = engine.trust.policy { return policy }
        return try await engine.trust.load()
    }

    private static func words(_ supplied: String, message: String?, session: String?, engine: NativeAgentEngine) async throws -> String {
        guard supplied.isEmpty, let message else { return supplied }
        guard let session else { throw FaceActRouter.failure("speech_session_missing", "This message has no conversation identity.") }
        if session.hasPrefix("contact:") {
            return try await engine.contactThreadMessage(String(session.dropFirst(8)), id: message).content
        }
        guard let found = try await engine.transcripts.savedMessage(message, in: session) else {
            throw FaceActRouter.failure("speech_message_missing", "The message is absent from the checked conversation.")
        }
        return found.content
    }

    private func reading(_ value: VoiceFace) -> VoiceFace {
        let owner = value.operation.uuidString
        var value = value
        value.phase = voice.isSpeaking(ownerID: owner) ? .speaking : .finished
        if value.phase == .speaking, value.message != nil, let active = voice.speakingAnswer { value.message = active }
        value.state = voice.failure(ownerID: owner).map { .unavailable(FaceActRouter.failure("speech_failed", $0)) } ?? .ready
        return value
    }

    private func watch(_ value: VoiceFace, tellsFailure: Bool = false) {
        operation = value.operation
        speech?.cancel()
        speech = Task { [weak self] in
            guard let self else { return }
            let last = await post(value)
            guard !Task.isCancelled else { return }
            speech = nil
            if tellsFailure, case .unavailable(let failure)? = last?.state {
                SystemToastCenter.shared.push(info: failure.localizedDescription)
            }
        }
    }

    private func post(_ initial: VoiceFace) async -> VoiceFace? {
        for await value in Observations({ self.reading(initial) }) {
            guard !Task.isCancelled else { return nil }
            await engine.face.post(value, at: .readAloud)
            guard value.phase == .speaking else { return value }
        }
        return nil
    }
}

extension VoiceOutputController {
    public static let sharedMessagePlayback = VoiceOutputController(
        failureMessage: { UserFacingError.message($0, action: $1) },
        failureCause: { UserFacingError.cause($0, action: $1) }
    )
}
