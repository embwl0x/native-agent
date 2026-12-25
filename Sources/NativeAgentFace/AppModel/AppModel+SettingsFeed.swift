import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+SettingsFeed.swift` | Finished settings readers and checked act replies |

extension AppModel {
    func checkedFaceAct(_ act: FaceAct) async throws -> FaceActReply {
        let reply = try await client.act(act)
        switch reply {
        case .cancelled: throw CancellationError()
        case .failed(let failure), .refused(let failure): throw failure
        default: return reply
        }
    }
    func committedFaceAct(_ act: FaceAct) async throws -> CommittedResult {
        let reply = try await checkedFaceAct(act)
        let result: CommittedResult
        switch reply {
        case .committed(let value): result = value
        default: throw PartCallError(code: "unconfirmed_reply", message: "I have not confirmed this operation's committed result.")
        }
        if let failure = result.publicationFailure { setFailureStatus(failure, action: "publish the saved result") }
        return result
    }
    var presentationHistory: SettingsFace.Window? {
        guard let connection = client.connectionID else { return nil }
        let window = face.slot(.settings).select("window", as: SettingsFace.self) { $0?.window }
        return window?.connection == connection ? window : nil
    }
    var settingsPersonaDisplayName: String {
        face.slot(.settings).select("persona.displayName", as: SettingsFace.self) { $0?.persona.displayName ?? "" }
    }
    var personaProfile: PersonalityProfile? {
        face.slot(.settings).select("persona.profile", as: SettingsFace.self) { $0?.persona.profile }
    }
    var personaDocuments: [PersonaDocSpec] {
        face.slot(.settings).select("persona.documents", as: SettingsFace.self) { $0?.persona.documents ?? [] }
    }
    var personaDocumentsIssue: String? {
        face.slot(.settings).select("persona.documentsIssue", as: SettingsFace.self) { $0?.persona.documentsIssue }
    }
    var settingsScreenCaptureEnabled: Bool? {
        face.slot(.settings).select("trust.screenCapture", as: SettingsFace.self) { $0?.trust.policy?.multimodalPolicy?.screen_capture }
    }
}
