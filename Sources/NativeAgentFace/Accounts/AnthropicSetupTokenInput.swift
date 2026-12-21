import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `AnthropicSetupTokenInput.swift` | A protected shared form sends transient setup-token bytes to the Anthropic owner; its Save and close are drawn by the setup sheet through a `FaceProtectedFormHandle`, and a save hands back to the sheet to read the account again |

struct AnthropicSetupTokenInput: View {
    let words: ProviderSetupWords
    let session: FacePageSession
    let handle: FaceProtectedFormHandle
    let close: () -> Void
    let saved: @MainActor () async -> Void
    @Environment(AppModel.self) private var appModel
    var body: some View {
        ProtectedFaceEntry {
            FaceProtectedForm(face: PartFace(sections: [
                .init(id: "anthropic.setup", rows: [],
                    block: .init(kind: "form", key: "anthropic.setup", fields: [
                        .init(id: "token", label: words.field, kind: "secret", placeholder: words.placeholder, required: true)
                    ], submit: [.init(id: "save", label: "Save", role: .primary, call: .init("anthropic.setup.save"))],
                    protected: true, receiver: FaceSecretReceiver.saveAnthropicSetupToken.name, doors: ["mac"]))
            ]), receiver: .saveAnthropicSetupToken, session: session, close: close, handle: handle) { input in
                do {
                    guard let secret = input.secrets["token"] else {
                        throw WireFailure(code: "token_required", message: "Paste the setup token first.", cause: nil, effects: .none)
                    }
                    if input.submission.checking {
                        return try FaceActOutcome.reply(await appModel.protectedFormAct(.readCredential(.anthropic(secret))))
                    }
                    let reply = try await appModel.protectedFormAct(.saveAnthropicSetupToken(secret: secret))
                    let outcome = try FaceActOutcome.protectedCommit(reply, words: "Setup token saved on this Mac.", fields: [.init(id: "token")])
                    await saved()
                    return outcome
                } catch { return .interrupted(error) }
            }
        }
    }
}
