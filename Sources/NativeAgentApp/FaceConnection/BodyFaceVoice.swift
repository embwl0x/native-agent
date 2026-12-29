import BodyRuntime
import Foundation
import NativeAgentCore
import ProviderRouting
import NativeAgentShared
import Observation
import MacNerves
// Blueprint: | `BodyFaceVoice.swift` | Body microphone, readings (`ReadAloud`), unsent speech and attachment intake for the window |

@MainActor
final class BodyFaceVoice {
    private let engine: NativeAgentEngine
    private struct Capture {
        let input: VoiceInputCapture
        var value: VoiceFace
        var watch: Task<Void, Never>?
    }
    private var captures: [UUID: Capture] = [:]
    private var opening: [UUID: VoiceInputCapture] = [:]

    init(engine: NativeAgentEngine) {
        self.engine = engine
        Task { await MacChatFiles.shared.reopen(engine.dataRoot) }
    }

    func close() async {
        let held = captures
        let unopened = opening
        captures.removeAll()
        opening.removeAll()
        for input in unopened.values { input.discardListening() }
        for capture in held.values { capture.watch?.cancel(); capture.input.discardListening() }
        for capture in held.values { await capture.watch?.value }
        for id in held.keys { await engine.face.remove(.voice(id)) }
        await engine.readAloud.close()
    }

    func handle(_ act: FaceAct) async throws -> FaceActReply {
        switch act {
        case .voice(let command): return try await voice(command)
        case .ingestAttachment(let transfer):
            let value = transfer.attachment
            if value.resource != nil {
                return Self.receipt(try await MacChatFiles.shared.keep(value, root: engine.dataRoot))
            }
            guard let bytes = value.bytes, bytes.count == value.byteCount else {
                throw BodyFaceServices.failure("attachment_bytes_missing", "I couldn’t read that attachment.")
            }
            return .artifact(.init(resource: nil, bytes: bytes, mimeType: value.mimeType, name: value.name, warnings: []))
        case .releaseAttachments(let ids):
            await MacChatFiles.shared.collect(engine.dataRoot, released: ids)
            return .acknowledged
        case .captureScreen:
            let png = try await NativeScreenCapture.captureScreen()
            return Self.receipt(try await MacChatFiles.shared.keepScreen(png, root: engine.dataRoot))
        default: throw FaceWireError.invalidFeedOrder
        }
    }

    private func voice(_ command: VoiceAct) async throws -> FaceActReply {
        switch command {
        case .beginDictation(let id, let session):
            guard captures[id] == nil, opening[id] == nil else {
                throw BodyFaceServices.failure("voice_operation_exists", "This dictation operation is already open.")
            }
            let input = VoiceInputCapture.forChat()
            opening[id] = input
            let permission = await input.requestPermission()
            guard opening[id] === input else {
                throw BodyFaceServices.failure("voice_cancelled", "Dictation was cancelled before it started.")
            }
            opening[id] = nil
            try Task.checkCancellation()
            if let cause = permission.errorMessage {
                throw BodyFaceServices.failure("voice_permission_required", cause)
            }
            input.startListening()
            guard input.isListening else {
                throw BodyFaceServices.failure("voice_capture_failed", input.errorMessage ?? "The microphone did not start.")
            }
            var value = VoiceFace(operation: id, session: session, message: nil,
                phase: .listening, text: input.transcript, attachment: nil, state: .ready)
            value.segments = input.hypothesis.segments
            captures[id] = Capture(input: input, value: value)
            await engine.face.post(value, at: .voice(id))
            guard captures[id]?.input === input else { throw CancellationError() }
            if Task.isCancelled {
                captures[id] = nil
                input.discardListening()
                await engine.face.remove(.voice(id))
                throw CancellationError()
            }
            captures[id]?.watch = Task { [weak self] in await self?.watchCapture(id) }
            return .voice(value)
        case .finishDictation(let id):
            guard let capture = captures[id] else { throw BodyFaceServices.failure("voice_operation_missing", "This dictation operation is not open.") }
            let result = await capture.input.stopListeningResult()
            let isFinal = if case .final = result { true } else { false }
            let attachment = capture.input.attachment
            let heard = capture.input.transcript
            let initial = capture.value
            let owned = captures[id]?.input === capture.input
            let watch = owned ? captures.removeValue(forKey: id)?.watch : nil
            watch?.cancel()
            if owned, case .partial = result { capture.input.discardListening() }
            let feed = engine.face
            let reply: Result<FaceActReply, any Error> = await settle {
                if owned {
                    await watch?.value
                    await feed.remove(.voice(id))
                }
                var value = initial
                value.segments = nil
                value.phase = .finished
                switch result {
                case .final(let text): value.text = text
                case .partial:
                    return .failure(BodyFaceServices.failure("voice_capture_partial", "Recognition ended before a final transcript was available."))
                case .failed(let cause):
                    let failure = BodyFaceServices.failure("voice_capture_failed", cause)
                    guard attachment != nil else { return .failure(failure) }
                    value.text = heard
                    value.state = .unavailable(failure)
                }
                do {
                    value.attachment = try await Self.faceAttachment(attachment)
                    return .success(.voice(value))
                } catch { return .failure(error) }
            }
            if !isFinal { try Task.checkCancellation() }
            return try reply.get()
        case .discardDictation(let id):
            if let input = opening.removeValue(forKey: id) {
                input.discardListening()
                let cancelled = VoiceFace(operation: id, session: nil, message: nil,
                    phase: .cancelled, text: nil, attachment: nil, state: .ready)
                return .voice(cancelled)
            }
            guard var capture = captures.removeValue(forKey: id) else {
                throw BodyFaceServices.failure("voice_operation_missing", "This dictation operation is not open.")
            }
            capture.watch?.cancel()
            capture.input.discardListening()
            await capture.watch?.value
            await engine.face.remove(.voice(id))
            capture.value.phase = .cancelled
            capture.value.text = nil
            capture.value.segments = nil
            return .voice(capture.value)
        case .speak(let id, let session, let message, let supplied):
            return .voice(await engine.readAloud.speak(supplied, id: id, session: session, message: message))
        case .stopSpeech(let id):
            await engine.readAloud.stop(id)
            let value = VoiceFace(operation: id, session: nil, message: nil,
                phase: .cancelled, text: nil, attachment: nil, state: .ready)
            return .voice(value)
        case .editUnsent(let id, let text):
            try await engine.unsentSpeech.edit(id, text: text)
            return .acknowledged
        case .sendUnsent(let id, let text):
            try await engine.unsentSpeech.sendHeld(id, text: text)
            return .acknowledged
        case .discardUnsent(let id):
            try await engine.unsentSpeech.discard(id)
            return .acknowledged
        }
    }

    private func watchCapture(_ id: UUID) async {
        guard let input = captures[id]?.input else { return }
        let changes = Observations { (input.hypothesis, input.isListening, input.isStopping, input.errorMessage, input.loudness) }
        for await read in changes {
            guard !Task.isCancelled, var capture = captures[id] else { return }
            capture.value.text = read.0.text
            capture.value.segments = read.0.segments
            capture.value.loudness = read.4
            capture.value.phase = read.2 ? .recognizing : read.1 ? .listening : .finished
            if let issue = read.3 { capture.value.state = .unavailable(BodyFaceServices.failure("voice_capture_failed", issue)) }
            captures[id]?.value = capture.value
            await engine.face.post(capture.value, at: .voice(id))
        }
    }

    @concurrent static func faceAttachment(_ attachment: MultimodalAttachment?) async throws -> FaceAttachment? {
        guard let attachment else { return nil }
        let bytes: Data
        if let decoded = Data(base64Encoded: attachment.base64) { bytes = decoded }
        else if let path = attachment.path { bytes = try Data(contentsOf: URL(fileURLWithPath: path)) }
        else { throw BodyFaceServices.failure("voice_attachment_missing", "The recorded audio has no readable bytes.") }
        return .init(id: attachment.id, name: attachment.name ?? attachment.id, mimeType: attachment.mime,
            byteCount: bytes.count, resource: nil, bytes: bytes, utterance: attachment.utterance)
    }

    private static func receipt(_ ready: FaceAttachment) -> FaceActReply {
        var receipt = ArtifactGrant(resource: nil, bytes: nil, mimeType: ready.mimeType, name: ready.name, warnings: [])
        receipt.local = ready
        return .artifact(receipt)
    }
}
