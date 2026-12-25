import Foundation
import Observation
import NativeAgentShared
// Blueprint: | `FaceVoiceInput.swift` | Operation-scoped renderer dictation actions and readback; what the microphone is doing, how loud the voice is, listening only once the body confirms it and closing until the body has released it |

@MainActor @Observable
final class FaceVoiceInput {
    private(set) var operation: UUID?
    private(set) var isStarting = false
    private var confirmed: FaceVoicePhase?
    private var isFinishing = false
    private var isClosed = false
    private var releasing = 0
    private var client: (any FaceClient)?

    enum Microphone { case off, opening, listening, closing, finishing }

    var microphone: Microphone {
        guard operation != nil else { return releasing > 0 ? .closing : .off }
        if isStarting { return .opening }
        let phase = part("phase") { $0?.phase } ?? confirmed
        if isClosed || phase == .recognizing || phase == .finished { return .finishing }
        if isFinishing { return .closing }
        return phase == .listening ? .listening : .opening
    }

    var errorMessage: String?
    private func part<Value: Equatable>(_ name: String, _ read: @escaping (VoiceFace?) -> Value) -> Value {
        guard let operation, let client else { return read(nil) }
        return client.face.slot(.voice(operation)).select(name, as: VoiceFace.self, read)
    }
    var isListening: Bool { microphone == .listening }
    var loudness: Double { part("loudness") { $0?.loudness ?? 0 } }

    func start(client: any FaceClient, session: String) async throws -> VoiceFace? {
        let id = UUID()
        self.client = client
        operation = id
        isStarting = true
        confirmed = nil
        isFinishing = false
        isClosed = false
        defer { if operation == id { isStarting = false } }
        errorMessage = nil
        let value: VoiceFace
        do {
            value = try voiceReply(await client.act(.voice(.beginDictation(id: id, session: session))), id: id)
        } catch {
            guard operation == id else { return nil }
            operation = nil
            isStarting = false
            self.client = nil
            throw error
        }
        guard operation == id else {
            await discard(id, client: client, allowMissing: true)
            return nil
        }
        confirmed = value.phase
        return value
    }

    func receive(_ value: VoiceFace) {
        guard value.operation == operation else { return }
        if value.phase == .recognizing || value.phase == .finished { isClosed = true }
        if case .unavailable(let failure) = value.state { errorMessage = failure.localizedDescription }
    }

    func finish() async throws -> VoiceFace {
        guard let id = operation, let client else {
            throw WireFailure(code: "dictation_not_started", message: "No dictation operation is open.", cause: nil, effects: .none)
        }
        isFinishing = true
        defer {
            if operation == id { operation = nil; self.client = nil }
        }
        let value = try voiceReply(try await client.act(.voice(.finishDictation(id: id))), id: id, keepingWords: true)
        try Task.checkCancellation()
        guard value.phase == .finished || value.phase == .cancelled else {
            throw WireFailure(code: "dictation_unsettled", message: "Dictation has not returned its final result.", cause: nil, effects: .unknown)
        }
        return value
    }

    func discardListening(finishing: Bool) {
        guard let current = operation, let client else { return }
        let wasStarting = isStarting
        operation = nil
        self.client = nil
        isStarting = false
        releasing += 1
        Task { @MainActor in
            defer { releasing -= 1 }
            await discard(current, client: client, allowMissing: wasStarting || finishing)
        }
    }

    private func discard(_ id: UUID, client: any FaceClient, allowMissing: Bool) async {
        do {
            _ = try voiceReply(await client.act(.voice(.discardDictation(id: id))), id: id)
        } catch let failure as WireFailure where allowMissing && failure.code == "voice_operation_missing" {
            return
        } catch {
            if operation == nil { errorMessage = error.localizedDescription }
        }
    }

    private func voiceReply(_ reply: FaceActReply, id: UUID, keepingWords: Bool = false) throws -> VoiceFace {
        switch reply {
        case .voice(let value) where value.operation == id:
            if case .unavailable(let failure) = value.state, !(keepingWords && value.attachment != nil) { throw failure }
            return value
        case .refused(let failure), .failed(let failure): throw failure
        default:
            throw WireFailure(code: "voice_reply_mismatch", message: "I did not return this voice operation.", cause: nil, effects: .unknown)
        }
    }
}
