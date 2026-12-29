import Foundation
import NativeAgentShared
// Blueprint: | `FaceActReply+Checks.swift` | What confirms each window request, distinguishing a saved change from its publication |

extension FaceActReply {
    func unexpected(_ expected: String) -> any Error {
        switch self {
        case .failed(let failure), .refused(let failure): return failure
        case .cancelled: return CancellationError()
        case .committed(let result):
            if let failure = result.publicationFailure { return failure }
        default: break
        }
        return FaceActionFeedback.unexpected(expected)
    }

    func confirmedCommit() throws -> CommittedResult {
        guard case .committed(let result) = self else { throw unexpected("a committed result") }
        return result
    }

    @discardableResult
    func checkedCommit() throws -> CommittedResult {
        let result = try confirmedCommit()
        if let failure = result.publicationFailure { throw failure }
        return result
    }

    func checkedMemorySave() throws -> String {
        guard case .string(let text) = try checkedValue() else { throw unexpected("the memory save result") }
        return text
    }

    func checkedAcknowledgement() throws {
        guard case .acknowledged = self else { throw unexpected("an acknowledgement") }
    }

    func checkedObservation(_ id: UUID) throws {
        guard case .observation(let confirmed) = self, confirmed == id else { throw unexpected("the requested observation identity") }
    }

    func checkedPersona(documents: Bool = false) throws -> PersonaSettingsFace {
        guard case .persona(let value) = self else { throw unexpected("the saved persona") }
        if let issue = documents ? value.documentsIssue : value.profileIssue {
            throw WireFailure(code: "persona_readback_unavailable", message: issue, cause: nil, effects: .unknown)
        }
        return value
    }

    func checkedValue() throws -> PartFace.Value {
        guard case .result(let value) = self else { throw unexpected("the requested readback") }
        return value
    }

    func checkedRegeneration(in session: String, choice: RetryChoice) throws {
        switch self {
        case .accepted(let place, _, _) where choice == .continueFromResults && place == session: return
        case .result(.object(let fields)) where choice != .continueFromResults && fields["session"]?.stringValue == session: return
        default: throw unexpected("the regeneration outcome for this conversation")
        }
    }

    @discardableResult
    func checkedVoice(_ id: UUID, keepingWords: Bool = false) throws -> VoiceFace {
        switch self {
        case .voice(let value) where value.operation == id:
            if case .unavailable(let failure) = value.state, !(keepingWords && value.attachment != nil) { throw failure }
            return value
        case .refused(let failure), .failed(let failure): throw failure
        default:
            throw WireFailure(code: "voice_reply_mismatch", message: "I did not return this voice operation.", cause: nil, effects: .unknown)
        }
    }

    static var unexpectedTranscript: WireFailure {
        WireFailure(code: "unexpected_transcript_reply", message: "The body returned an unexpected transcript reply.",
                    cause: "Inspect the face act handler and its reply contract.", effects: .unknown)
    }
}
