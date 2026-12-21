import Foundation
import Observation
import NativeAgentShared
// Blueprint: | `FaceVoiceInput.swift` | Operation-scoped renderer dictation actions and readback |

@MainActor @Observable
final class FaceVoiceInput {
    private(set) var operation: UUID?
    private(set) var isStarting = false
    private var client: (any FaceClient)?
    var errorMessage: String?
    private func part<Value: Equatable>(_ name: String, _ read: @escaping (VoiceFace?) -> Value) -> Value {
        guard let operation, let client else { return read(nil) }
        return client.face.slot(.voice(operation)).select(name, as: VoiceFace.self, read)
    }
    var isListening: Bool { part("listening") { $0?.phase == .listening } }
    var isStopping: Bool { part("recognizing") { $0?.phase == .recognizing } }

    func start(client: any FaceClient, session: String) async throws -> VoiceFace? {
        let id = UUID()
        self.client = client
        operation = id
        isStarting = true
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
        return value
    }

    func receive(_ value: VoiceFace) {
        guard value.operation == operation else { return }
        if case .unavailable(let failure) = value.state { errorMessage = failure.localizedDescription }
    }

    func finish() async throws -> VoiceFace {
        guard let id = operation, let client else {
            throw WireFailure(code: "dictation_not_started", message: "No dictation operation is open.", cause: nil, effects: .none)
        }
        defer {
            if operation == id { operation = nil; self.client = nil }
        }
        let value = try voiceReply(try await client.act(.voice(.finishDictation(id: id))), id: id)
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
        Task { @MainActor in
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

    private func voiceReply(_ reply: FaceActReply, id: UUID) throws -> VoiceFace {
        switch reply {
        case .voice(let value) where value.operation == id:
            if case .unavailable(let failure) = value.state { throw failure }
            return value
        case .refused(let failure), .failed(let failure): throw failure
        default:
            throw WireFailure(code: "voice_reply_mismatch", message: "I did not return this voice operation.", cause: nil, effects: .unknown)
        }
    }
}
