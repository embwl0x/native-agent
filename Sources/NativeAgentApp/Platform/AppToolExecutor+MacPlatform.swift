import BodyRuntime
import PersistenceCore
import Foundation
import MindCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import DeskCore
import ProviderRouting

import CoreGraphics
// Blueprint: | `AppToolExecutor+MacPlatform.swift` | Native browser, notification, away and Doctor bindings |

extension AppToolExecutor {
    @MainActor
    static func doctorStatus(repair: Bool?, checkID: String?, turn: Turn) async throws -> JSONValue {
        guard let appModel = ApplicationLifetime.shared.appModel else {
            return AppToolExecutor.unattachedFailure()
        }
        let measured: DoctorFacade.Measurement?
        if let repair {
            do { measured = try await appModel.runDoctor(repair: repair, repairScope: .button, checkID: checkID, turn: turn) }
            catch is CancellationError { throw CancellationError() }
            catch {
                let reason = UserFacingError.message(error, action: "run the health checks")
                return AppToolExecutor.failure("doctor_unavailable", reason)
            }
        } else { measured = nil }
        return try await appModel.engine.doctor.toolStatusEnvelope(repair: repair == true, reading: repair == nil ? checkID : nil,
            measured: measured, turn: turn)
    }

    convenience init(
        interactions: InlineInteractionCoordinator,
        securityCenter: SecurityCenter,
        enforceAutonomySecurity: Bool,
        agentJobs: AgentJobService
    ) {
        self.init(
            interactions: interactions, securityCenter: securityCenter, agentJobs: agentJobs, enforceAutonomySecurity: enforceAutonomySecurity,
            browserActionRunner: { actionId, dryRun, input, turn, execution in
                try await Self.defaultBrowserActionRunner(actionId: actionId, dryRun: dryRun, input: input,
                    dataRoot: securityCenter.dataRoot, turn: turn, execution: execution)
            },
            chrome: { NativeAgentEngine.live.chrome },
            motorActionObserver: { await NativeAgentEngine.liveCognition?.observeMotorActionState($0) },
            mobileNotificationSender: { note, userInfo, turn in
                try await Self.defaultMobileNotificationSender(note, userInfo: userInfo, router: AttentionRouter.shared, turn: turn)
            },
            macNotificationSender: { note, turn in
                await NativeAgentNotifications.postMessage(title: note.title, subtitle: note.subtitle, body: note.message, router: .shared, turn: turn)
            },
            macIntegrationPermissionStore: .shared,
            doctorStatusProvider: { try await Self.doctorStatus(repair: $0, checkID: $1, turn: $2) },
            telegramStatusProvider: { try await TelegramFacade(dataRoot: PersistenceCore.defaultDataRoot()).toolStatusEnvelope() },
            humanConversationReplyHandler: { input, turn in
                try await NativeAgentEngine.live.agents.humanReplies.reply(turn: turn, input: input)
            },
            proactiveSpeechClient: { NativeAgentEngine.forRoot($0).chatClient(profile: .background) },
            attention: { AttentionRouter.shared },
            quietHost: {
                ApplicationLifetime.shared.appModel.map { model in
                    AppQuietToolHost(model, face: try? BodyFacePresentation.current(model: model))
                }
            },
            presentation: AppQuietToolPresentation(),
            actionExecution: .init(invocation: .init(), deadlines: .init(), turnWork: .init()),
            bindPresentation: { turn in
                guard let model = ApplicationLifetime.shared.appModel else {
                    if turn[FacePresentationPart.self] != nil { throw FaceWireError.disconnected }
                    return nil
                }
                let target: BodyFacePresentation
                if let connection = turn[FacePresentationPart.self] {
                    target = BodyFacePresentation(connection: connection, model: model)
                } else if let attached = try? BodyFacePresentation.current(model: model) {
                    target = attached
                } else { return nil }
                return AppToolPresentationBinding(host: { AppQuietToolHost(model, face: target) }, presentation: target)
            }
        )
    }
    static func defaultBrowserActionRunner(
        actionId: String,
        dryRun: Bool,
        input: [String: JSONValue], dataRoot: URL, turn: Turn, execution: AppActionExecution
    ) async throws -> JSONValue {
        return try await defaultBrowserActionRunner(
            actionId: actionId, dryRun: dryRun, input: input,
            chrome: { NativeAgentEngine.forRoot(dataRoot).chrome },
            motorActionObserver: { await NativeAgentEngine.liveCognition?.observeMotorActionState($0) },
            platform: BrowserToolPlatformPort(
                setUpChrome: {
                    (try await ChromeExtensionFolder.setUp(turn: turn,
                        context: execution.macOperation(dataRoot: NativeAgentEngine.live.dataRoot)), "Chrome connected.")
                },
                readStatus: {
                    try await BrowserActionRoutes.app.visibleBrowserStatus(JSONValue.fromEncodable(
                        try await RuntimeReadouts.getBrowserStatus(dataRoot: dataRoot)))
                },
                runNativeAction: { actionId, dryRun, input, turn, execution in
                    let receipt = try await NativeActionRoutes.runNativeAction(
                        id: actionId, dryRun: dryRun, input: try jsonObjectToAny(input), dataRoot: dataRoot, browser: .app,
                        turn: turn, execution: execution)
                    return try JSONValue.fromEncodable(receipt)
                }
            ), dataRoot: dataRoot, turn: turn, execution: execution)
    }

    private static func jsonObjectToAny(_ input: [String: JSONValue]) throws -> [String: Any] {
        let data = try JSONValue.object(input).serializedData(pretty: false)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ToolFailureError("The native action arguments did not serialize as an object. Nothing ran.",
                effects: .none, code: "invalid_arguments")
        }
        return object
    }


}
