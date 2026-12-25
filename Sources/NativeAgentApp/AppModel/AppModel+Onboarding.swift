import BodyRuntime
import Foundation
import MindCore
// Blueprint: | `AppModel+Onboarding.swift` | `AppModel`: once a chat model can answer, let a new agent say its hello in the open conversation |

@MainActor
extension AppModel {
    func greet() async -> String? {
        guard !activeChatSessionId.isEmpty, engine.providers.settingsError == nil, engine.providers.chatCanBegin else { return nil }
        do {
            if try await Birth.greet(in: activeChatSessionId, engine: engine) { AppDelegate.registerLoginItemInBackground() }
            return nil
        } catch {
            statusText = error.localizedDescription
            return error.localizedDescription
        }
    }
}
