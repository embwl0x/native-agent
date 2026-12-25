import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `BodyFaceWorks.swift` | What became of one piece of work the window asked for by its operation id (a Make export, an image made again): still under way, its own result or its own failure, for the window's Check and for the same id asked again, which runs nothing (an export waiting for its place goes on); this process's record only, so work from before a restart is said to be unknown |

@MainActor
final class BodyFaceWorks {
    private var works = FaceActLedger<Result<FaceActReply, WireFailure>>()

    func perform(_ id: UUID?, _ work: @MainActor () async throws -> FaceActReply) async throws -> FaceActReply {
        guard let id else { return try await work() }
        switch works.admit(id) {
        case nil: break
        case .ended(.success(.makeExportChoice))?: works.resume(id)
        case .ended(let result)?: return try result.get()
        case .running(let since)?:
            throw WireFailure(code: "work_under_way", message: FaceActOutcome.underWay(since: since).words ?? "", cause: nil, effects: .unknown)
        }
        do {
            let reply = try await work()
            works.end(id, .success(reply))
            return reply
        } catch {
            works.end(id, .failure(Self.failure(error)))
            throw error
        }
    }

    func read(_ id: UUID) -> FaceActOutcome {
        switch works[id] {
        case nil:
            FaceActOutcome(words: "I have no record of this one; I may have restarted since. Look for what it was making before doing it again.",
                           effects: .unknown)
        case .running(let since)?:
            .underWay(since: since)
        case .ended(.failure(let failure))?:
            FaceActOutcome(failure: failure, effects: failure.effects, accepted: true)
        case .ended(.success(.makeExportChoice))?:
            FaceActOutcome(words: "Nothing was exported: it was waiting for you to choose a place.", effects: .none, accepted: true)
        case .ended(.success(.committed(let result)))?:
            FaceActOutcome(words: Self.words(result.value) ?? "It finished.", effects: .known, accepted: true)
        case .ended(.success)?:
            FaceActOutcome(words: "It finished.", effects: .known, accepted: true)
        }
    }

    private static func words(_ value: PartFace.Value) -> String? {
        if case .object(let fields) = value { return fields["words"]?.stringValue }
        return value.stringValue
    }

    private static func failure(_ error: any Error) -> WireFailure {
        if let failure = error as? WireFailure { return failure }
        if error is CancellationError {
            return .init(code: "work_stopped", message: "It was stopped before it finished.", cause: nil, effects: .unknown)
        }
        return .init(code: "body_act_failed", message: "The requested action could not finish.",
                     cause: NativeAppSecretRedactor.redactText(error.localizedDescription), effects: .unknown)
    }
}
