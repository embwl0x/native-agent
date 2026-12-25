import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FaceActRouter+SettingsPrivacy.swift` | Typed credential redaction for body failures and probe replies before either face transport |

extension FaceActRouter {
    static func redacted(_ probe: ProviderTestReply, act: FaceAct) -> ProviderTestReply {
        func scrub(_ text: String) -> String {
            redacted(.init(code: "credential_text", message: text, cause: nil, effects: .none), act: act).message
        }
        var result = probe.result
        result.provider_id = scrub(result.provider_id)
        result.response = result.response.map(scrub)
        result.model_used = result.model_used.map(scrub)
        result.detail = result.detail.map(scrub)
        result.error = result.error.map(scrub)
        result.cause = result.cause.map(scrub)
        result.credential = result.credential.map(scrub)
        return .init(result: result, credentialReady: probe.credentialReady, credentialMatches: probe.credentialMatches)
    }

    static func redactedValue(_ value: PartFace.Value, act: FaceAct) -> PartFace.Value {
        switch value {
        case .string(let text):
            return .string(redacted(.init(code: "credential_text", message: text, cause: nil, effects: .none), act: act).message)
        case .array(let values): return .array(values.map { redactedValue($0, act: act) })
        case .object(let fields): return .object(fields.mapValues { redactedValue($0, act: act) })
        case .int, .double, .bool, .null: return value
        }
    }
    static func redacted(_ failure: WireFailure, act: FaceAct) -> WireFailure {
        let secrets: [Data]
        switch act {
        case .savePageSecret(_, let secret): secrets = [secret]
        case .readCredential(let request): secrets = request.secrets
        case .saveProviderConnection(let request): secrets = request.secret.map { [$0] } ?? []
        case .testProvider(let request): secrets = request.secret.map { [$0] } ?? []
        case .saveAnthropicSetupToken(let secret): secrets = [secret]
        case .answerCard(let answer): secrets = Array(answer.secrets.values)
        case .saveConnectorCredentials(let request): secrets = Array(request.fields.values)
        case .importGrokCredentials(let request): secrets = [request.secret]
        case .pageAct(let request):
            secrets = request.value.map(secretText) ?? []
        case .runMacControl(let request): secrets = request.arguments.values.flatMap(secretText)
        case .deskCommand(let request): secrets = request.arguments.values.flatMap(secretText)
        case .senseViewEvent(_, _, let value): secrets = secretText(value)
        case .attach, .observe, .pageSight, .layPage, .unobserve, .refresh, .frameApplied, .cancelRequest,
             .restoreConversation, .createConversation, .selectConversation,
             .archiveConversation, .clearConversation, .pinConversation, .unpinConversation,
             .stop, .followMessage, .regenerate, .exportConversation, .appendSlashHelp,
             .requestDocument, .readRun, .setSurfaceExpanded, .readConversation,
             .readStepThings, .readOpenWords, .takeBack, .findInTranscript, .readSittings, .sightView, .takeOut, .visibleReplies:
            secrets = []
        case .readProviderAccount, .saveChatChoice, .disconnectProvider, .beginOAuth, .signOutProvider, .decideCodexCLIConsent,
             .repairCodexCLIConsent, .verifyCardOnReturn, .openCard:
            secrets = []
        case .setPreference, .applyTrustPreset, .setEmbeddingDownload, .reindexSpotlight,
             .requestUpdate, .updateInteraction, .forgetMemory, .cognition:
            secrets = []
        case .renameConversation, .writing, .send, .revise, .remember, .commitNote, .writeScratch, .searchMemories,
             .readPersona, .savePersonaName, .savePersonaDocument, .onboarding,
             .createDeskTask, .addDeskNote, .research, .exportMake, .readMake, .readMark, .findMade, .readWork, .sendContactMessage, .stopContactMessage,
             .resendContactMessage, .ingestAttachment, .releaseAttachments, .captureScreen, .openBrowser, .voice:
            secrets = []
        case .handBackMacControl, .reportScene, .followSettled, .sawNews, .reportProtectedWindows, .reportOverlayWindows, .reportInspector,
             .notificationResponse, .letGoReply, .hud, .quitBody:
            secrets = []
        }
        func scrub(_ value: String) -> String {
            NativeAppSecretRedactor.redactText(FaceSecretRedaction.text(value, secrets: secrets))
        }
        var clean = failure
        clean.message = scrub(failure.message)
        clean.cause = failure.cause.map(scrub)
        clean.fields = failure.fields?.mapValues(scrub)
        clean.committed = failure.committed?.map { field in
            if case .saveProviderConnection = act, ["authMode", "model"].contains(field.id) {
                return FaceCommittedField(id: field.id, value: field.value.map { redactedValue($0, act: act) })
            }
            if case .resendContactMessage = act, field.id == "message_facts" {
                return FaceCommittedField(id: field.id, value: field.value.map { redactedValue($0, act: act) })
            }
            return FaceCommittedField(id: field.id)
        }
        return clean
    }

    private static func secretText(_ value: PartFace.Value) -> [Data] {
        switch value {
        case .string(let text): return [Data(text.utf8)]
        case .array(let values): return values.flatMap(secretText)
        case .object(let fields): return fields.values.flatMap(secretText)
        case .int, .double, .bool, .null: return []
        }
    }
}
