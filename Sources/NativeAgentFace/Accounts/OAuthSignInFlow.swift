import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `OAuthSignInFlow.swift` | `OAuthSignInFlow`: one provider's browser sign-in run and its credential acts (sign out, Codex CLI consent), held by whichever view draws the Sign in button |

@MainActor @Observable final class OAuthSignInFlow {
    let provider: OAuthProvider
    private(set) var running = false
    private(set) var acting = false
    var lastError: String?
    var notice: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(provider: OAuthProvider) { self.provider = provider }

    var busy: Bool { running || acting }

    func start(_ appModel: AppModel, then finished: (@MainActor () async -> Void)? = nil) {
        guard !busy else { return }
        running = true
        lastError = nil
        let id = provider.id
        task = Task { [weak self] in
            defer { self?.running = false; self?.task = nil }
            do {
                let result = try await appModel.committedFaceAct(.beginOAuth(provider: id))
                if let failure = result.publicationFailure { appModel.systemToasts.push(error: failure.localizedDescription) }
                await finished?()
            } catch {
                self?.lastError = Task.isCancelled || error is CancellationError ? "Sign-in cancelled." : error.localizedDescription
            }
        }
    }

    func cancel() { task?.cancel() }

    func act(_ act: FaceAct, _ appModel: AppModel, onSuccess: (@MainActor () -> Void)? = nil) {
        guard !busy else { return }
        acting = true
        lastError = nil
        Task { [weak self] in
            defer { self?.acting = false }
            do {
                _ = try await appModel.committedFaceAct(act)
                onSuccess?()
            } catch {
                self?.lastError = error.localizedDescription
            }
        }
    }
}
