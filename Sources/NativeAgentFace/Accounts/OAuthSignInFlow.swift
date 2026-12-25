import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `OAuthSignInFlow.swift` | `OAuthSignInFlow`: one provider's browser sign-in run with the result spoken once for VoiceOver and its credential acts (sign out, Codex CLI consent), held by AppModel across setup, chat and Providers |

@MainActor @Observable final class OAuthSignInFlow {
    let provider: OAuthProvider
    var running: Bool { task != nil }
    private(set) var acting = false
    private(set) var lastError: String?
    private var task: Task<Void, Never>?

    init(provider: OAuthProvider) { self.provider = provider }

    var busy: Bool { running || acting }

    func start(_ appModel: AppModel) {
        guard !busy else { return }
        lastError = nil
        let id = provider.id, name = provider.displayShort
        task = Task { [weak self] in
            defer { self?.task = nil }
            do {
                let result = try await appModel.committedFaceAct(.beginOAuth(provider: id))
                if let failure = result.publicationFailure { appModel.systemToasts.push(error: failure.localizedDescription) }
                else { Aloud.say("Signed in to " + name) }
            } catch {
                let failure = error as? WireFailure
                let withdrawn = failure?.code == "face_act_cancelled" && failure?.effects == FaceEffects.none
                let cancelled = error is CancellationError || withdrawn
                self?.lastError = cancelled ? "Sign-in cancelled." : error.localizedDescription
                Aloud.say(cancelled ? name + " sign-in cancelled." : "Check the " + name + " sign-in. I couldn’t confirm it.")
            }
        }
    }

    func cancel() { task?.cancel() }

    func act(_ act: FaceAct, _ appModel: AppModel, onSuccess: (@MainActor () -> Void)? = nil) {
        guard !acting else { return }
        if case .signOutProvider = act { cancel() }
        else if running { return }
        let pending = task
        acting = true
        Task { [weak self] in
            defer { self?.acting = false }
            await pending?.value
            self?.lastError = nil
            do {
                _ = try await appModel.committedFaceAct(act)
                onSuccess?()
            } catch {
                self?.lastError = error.localizedDescription
            }
        }
    }
}
