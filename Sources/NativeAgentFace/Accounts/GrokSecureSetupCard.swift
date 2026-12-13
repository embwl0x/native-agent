import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `GrokSecureSetupCard.swift` | Shared protected routine entry sends transient credentials to the native Grok owner |

struct GrokSecureSetupCard: View {
    let contact: String
    let operation: UUID
    @Environment(AppModel.self) private var appModel
    @State private var session = FacePageSession()
    private var botRow: PartFace.Row? {
        let rowID = "agent-grok-bot:" + contact
        return appModel.face.slot(.page("connectors")).select("grok.bot." + contact, as: PartFaceSnapshot.self) {
            $0?.drawnFace?.allRows.first { $0.id == rowID }
        }
    }
    private func face(botRow: PartFace.Row?) -> PartFace {
        PartFace(title: "Routine credentials", sections: [
            .init(id: "grok.bot", rows: [], block: .init(kind: "form", key: "grok.bot", fields: [
                .init(id: "name", label: "Bot name", required: true)
            ], submit: [.init(id: "bot", label: "Use this bot", call: botRow?.control?.call)]))
        ])
    }
    var body: some View {
        let botRow = self.botRow
        ProtectedFaceEntry {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                FaceView(face: face(botRow: botRow).stampingPageRevision(botRow?.pageRevision), door: door, session: session)
                FaceProtectedForm(face: PartFace(sections: [
                    .init(id: "grok.credentials", rows: [], block: .init(kind: "form", key: "grok.credentials", fields: [
                        .init(id: "credentials", label: "Routine credentials", kind: "secret",
                            placeholder: "Paste the webhook address and key (one after the other, or {\"url\":…,\"key\":…})",
                            required: true)
                    ], submit: [.init(id: "save", label: "Save to Keychain", role: .primary, call: .init("grok.credentials.save"))],
                        protected: true, receiver: FaceSecretReceiver.importGrokCredentials.name, doors: ["mac"]))
                ]), receiver: .importGrokCredentials, session: session) { input in
                    do {
                        guard let secret = input.secrets["credentials"] else {
                            throw WireFailure(code: "grok_credentials_required", message: "Enter the routine credentials.",
                                cause: nil, effects: input.submission.checking ? .unknown : .none)
                        }
                        let request = GrokCredentialWrite(operation: operation, contact: contact, secret: secret)
                        if input.submission.checking {
                            return try FaceActOutcome.reply(await appModel.protectedFormAct(.readCredential(.grok(request))))
                        }
                        let reply = try await appModel.protectedFormAct(.importGrokCredentials(request))
                        return try .protectedCommit(reply, words: "Routine credentials saved to Keychain.", fields: [.init(id: "credentials")])
                    } catch { return .interrupted(error) }
                }
            }
        }
        .modifier(FaceObservation(demand: .key(.page("connectors"))))
    }
    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: { _ in }, waitingOn: "Grok setup") { submission in
            do {
                let value = submission.values?["name"]
                let call = submission.expectedCall
                let reply = try await appModel.protectedFormAct(.pageAct(.init(page: "connectors",
                    row: "agent-grok-bot:" + contact, action: "set", value: value,
                    expectedRevision: nil, expectedCall: value.map { call.setting($0) } ?? call,
                    answers: true, operation: submission.id, checking: submission.checking,
                    expectedPageRevision: submission.expectedPageRevision)))
                let outcome = try FaceActOutcome.reply(reply)
                return outcome
            } catch { return .interrupted(error) }
        }
    }
}
