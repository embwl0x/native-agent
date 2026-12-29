import BodyRuntime
import MacNerves
import SenseCore
import MindCore
import ProviderRouting
import PersistenceCore
import Foundation
import DeskCore
import SwiftUI
import UserNotifications
import ServiceManagement
import NativeAgentShared
import NativeAgentCore
import OSLog
@_exported import BodyRuntime
// Blueprint: | `NativeAgentApp.swift` | App lifecycle, runtime composition and release of what is held for the user at launch, when the network returns and when a door changes |

@MainActor
enum NativeAgentHotkeyBootstrap {
    static func start(appModel: AppModel) {
        ShotgunController.shared.attach(appModel: appModel)
        PointerAsk.shared.attach(appModel: appModel)
        let hotkeyManager = GlobalHotkey.shared
        let unsent = appModel.engine.unsentSpeech
        let voiceTurn = GlobalHotkeyVoiceTurn(
            destination: {
                (try? BodyFacePresentation.current(model: appModel))?.scene?.selectedSession ?? appModel.engine.selectedConversationID
            },
            capture: { VoiceInputCapture.forChat() },
            prepare: { [openings = appModel.engine.openings] words, session in await openings.hold(words, in: session, surface: "chat") },
            send: { said in
                try await unsent.send(said.words, clip: BodyFaceVoice.faceAttachment(said.clip), id: said.id, session: said.session)
            },
            keepUnsent: { said, reason in
                var clip: FaceAttachment?
                var reason = reason
                do { clip = try await BodyFaceVoice.faceAttachment(said.clip) }
                catch { reason += " The recording could not be kept: \(error.localizedDescription)" }
                await unsent.keep(said.words, clip: clip, id: said.id, session: said.session, reason: reason)
            },
            report: { message in
                appModel.statusText = message
                NativeAgentNotifications.post(title: "Push to talk", body: message)
            }
        )
        Task { [engine = appModel.engine] in
            for await isHeld in Observations({ MicrophoneFloor.shared.isHeld }) {
                await engine.face.post(MicrophoneFace(isHeld: isHeld), at: .microphone)
            }
        }
        hotkeyManager.onOpenWindow = { AppDelegate.requestFaceWindowIfInstalled(destination: .chat, summon: true) }
        hotkeyManager.onVoiceStart = { voiceTurn.beginVoiceTurn() }
        hotkeyManager.onVoiceEnd = { voiceTurn.endVoiceTurn() }
        hotkeyManager.onVoiceCancel = { voiceTurn.cancelVoiceTurn() }

        hotkeyManager.setEnabled(UserDefaults.standard.object(forKey: "globalHotkeyEnabled") as? Bool ?? true)
    }
}

@main
enum NativeAgentAppMain {
    @MainActor
    static func main() {
        PeerTrust.install()
        if SystemPermissionPreflight.runGrantProbeIfRequested() { return }
        if AppRelaunch.runRelaunchHelperIfRequested() { return }
        if ToolDispatcher.runScheduledInstallerHelperIfRequestedBlocking() { return }
        NativeAgentEngine.prepareProcessFileLimit()
        guard !NativeAgentLaunchPreflight.shouldSuppressGUIStart() else {
            NativeAgentLaunchPreflight.writeSuppressedLaunchReceipt()
            return
        }

        NativeAgentEnginePorts.installAppPorts(NativeAgentEnginePorts.mounted)

        _ = SystemPermissionPreflight.grantedAtLaunch
        _ = NSApplication.shared
        guard AppDelegate.claimSingleAppInstance() else { return }
        if InstallPaths.isPassing(bundle: Bundle.main.bundleURL) { return MoveIn.run() }
        MoveIn.ejectWhereItCameFrom()
        NativeAgentApp.main()
    }
}

private enum NativeAgentLaunchPreflight {
    static func shouldSuppressGUIStart(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        executablePath: String = CommandLine.arguments.first ?? ""
    ) -> Bool {
        guard environment["CODEX_SHELL"] == "1" else { return false }
        return NSString(string: executablePath).standardizingPath
            .hasSuffix("/dist/NativeAgent.app/Contents/MacOS/NativeAgentApp")
    }

    static func writeSuppressedLaunchReceipt() {
        let message = """
            NativeAgent: refusing to launch the dist GUI bundle from a Codex shell; use script/install_app.sh and probe the installed app through the \
            authenticated bridge.\n
            """
        FileHandle.standardError.write(Data(message.utf8))
    }
}

struct AppBackgroundWorkHost: EngineBackgroundWorkHost {
    @MainActor var activityWatch: ActivityWatchController { .shared }
    var attention: AttentionRouter { .shared }
    var approvals: ApprovalExecution { .app() }
    func runAutoDoctor(checks: DoctorChecks, dataRoot: URL) async throws -> DoctorReport {
        try await AppDoctorPort(dataRoot: dataRoot).runtime.runDoctor(
            repair: true, repairScope: .automatic, checks: checks)
    }

    func makeCompletionSender(
        dataRoot: URL,
        silentTelegram: Bool,
        authorizeTelegramReply: @escaping @Sendable (TelegramConfig, Int) -> Bool
    ) -> any AgentBridgeCompletionSending {
        EngineAgentBridgeCompletionSender(engine: { .live }, router: { .shared }, dataRoot: dataRoot, silentTelegram: silentTelegram,
            authorizeTelegramReply: authorizeTelegramReply)
    }

    var speechPermission: SpeechPermissionSnapshot {
        Self.speechSnapshot(SystemPermissionPreflight.status(.speechRecognition))
    }

    func requestSpeechPermissionIfNotDetermined() async -> SpeechPermissionSnapshot {
        Self.speechSnapshot(await SystemPermissionPreflight.requestSpeechRecognitionIfNotDetermined())
    }

    private static func speechSnapshot(_ status: SystemPermissionStatus) -> SpeechPermissionSnapshot {
        SpeechPermissionSnapshot(rawValue: status.rawValue, isGranted: status == .granted,
            warningSummary: SystemPermissionPreflight.warningSummary(for:
                SystemPermissionSnapshot(capability: .speechRecognition, status: status)),
            settingsLink: SystemPermissionPreflight.settingsURL(for: .speechRecognition)?.absoluteString)
    }


}

struct NativeAgentApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var coordinator = ApplicationLifetime.shared

    init() {
        if !UserDefaults.standard.bool(forKey: "CGFontRenderingFontSmoothingDisabled") {
            UserDefaults.standard.set(true, forKey: "CGFontRenderingFontSmoothingDisabled")
        }
        NativeAgentEngine.validateProvidersAtLaunch()
    }

    @MainActor
    static func prepare() async -> Bool {
        let dataRoot = PersistenceCore.defaultDataRoot()
        guard await NativeAgentEngine.prepareStateAtLaunch(
            dataRoot: dataRoot,
            currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            resources: Bundle.main.resourceURL,
            rootInUse: AppDelegate.presentRootInUse,
            publicReleaseUnavailable: AppDelegate.presentPublicReleaseDataRootError,
            dataUnavailable: AppDelegate.presentDataUnavailable,
            confirmMissingRoots: AppDelegate.confirmLaunchWithMissingRoots,
            rootStands: { AppDelegate.beginFaceProcess(dataRoot: dataRoot) }
        ), !Task.isCancelled else { return false }
        SensesAssembly.install(dataRoot: dataRoot)
        let appModel = AppModel()
        let platformActs = BodyPlatformActHandler(appModel: appModel)
        await platformActs.configure()
        do { try await appModel.engine.faceActs.installPlatform(platformActs) }
        catch {
            appModel.setFailureStatus(error, action: "install the body settings owner")
            return false
        }
        if let authority = AppActions.faceAuthority(host: AppQuietSettingsHost(appModel)) { await appModel.engine.pages.marks(authority) }
        guard !Task.isCancelled else { return false }
        do {
            try AppDelegate.joinFaceProcess(source: appModel.engine.face,
                handler: appModel.engine.faceActs, services: platformActs)
        } catch {
            appModel.setFailureStatus(error, action: "install the window process owner")
            AppDelegate.presentFaceUnavailable(error)
        }

        MacWorkContinuation.capture = { text, taskReference in
            await appModel.captureMacWorkContinuation(text, taskReference: taskReference)
        }

        ApplicationLifetime.shared.appModel = appModel
        ModuleLog.app("[launch] body ready")
        if AppDelegate.windowIsWanted { AppDelegate.requestInitialFaceWindow() }
        return true
    }

    var body: some Scene {

        MenuBarExtra("NativeAgent", systemImage: "brain.head.profile") {
            if let appModel = coordinator.appModel { MenuBarAskItems(appModel: appModel) }
            MenuBarOpenButton()
            Divider()
            Menu("Maintenance", systemImage: "wrench.and.screwdriver") {
                Button("Refresh status", systemImage: "arrow.clockwise") {
                    Task { await coordinator.appModel?.refreshAll() }
                }
                .disabled(coordinator.appModel == nil)
                Button("Run health checks", systemImage: "stethoscope") {
                    Task {
                        guard let appModel = coordinator.appModel else { return }
                        do {
                            try await appModel.runDoctor(repair: false)
                            NativeAgentNotifications.post(title: "NativeAgent health checks", body: "Health checks finished")
                        } catch is CancellationError {
                            return
                        } catch {
                            NativeAgentNotifications.post(title: "NativeAgent health checks",
                                body: UserFacingError.message(error, action: "run the health checks"))
                        }
                    }
                }
                .disabled(coordinator.appModel == nil)
                Button("Show browser window", systemImage: "safari") {
                    BrowserWindowController.shared.showWindow()
                }
                .disabled(coordinator.appModel == nil)
                Divider()
                Button("Restart app", systemImage: "arrow.triangle.2.circlepath") {
                    AppRelaunch.relaunchApp(
                        terminate: AppDelegate.terminateFromRunLoop,
                        onSpawnFailure: {
                            ModuleLog.app("[relaunch] failed to spawn relaunch helper for %@: %@", Bundle.main.bundlePath, "\($0)")
                        })
                }
            }
            if let appModel = coordinator.appModel {
                Text(MenuBarStatusPresentation.line(statusText: appModel.statusText,
                    health: appModel.face.slot(.counts).select("health", as: CountsFace.self) { $0?.statuses.health }))
            }
        }

        MenuBarExtra(
            "Activity capture is recording",
            systemImage: "record.circle",
            isInserted: activityCaptureIndicatorBinding
        ) {
            if let appModel = coordinator.appModel { ActivityCaptureMenuBarContent(appModel: appModel) }
        }
    }

    private var activityCaptureIndicatorBinding: Binding<Bool> {
        Binding(
            get: {
                coordinator.appModel?.face.slot(.counts).select("capture.recording", as: CountsFace.self) {
                    $0?.statuses.capture?.isCapturing
                } == true
            },
            set: { _ in }
        )
    }
}

private struct ActivityCaptureMenuBarContent: View {
    let appModel: AppModel

    private var capture: ActivityCaptureFace? {
        appModel.face.slot(.counts).select("capture", as: CountsFace.self) { $0?.statuses.capture }
    }

    var body: some View {
        if let capture {
            switch capture.availability {
            case .reading: Text("Reading the activity capture policy…")
            case .unavailable(let issue): Text("Activity capture policy is unavailable. \(issue)")
            case .available:
                Text("Recording which apps you use — app name and duration"
                    + (capture.capturesTitles ? ", plus window titles." : ", no window titles."))
            }
        } else {
            Text("Waiting for activity capture status…")
        }
        Divider()
        Button("Stop recording", systemImage: "stop.circle") {
            Task { await appModel.engine.activityWatch.setCaptureEnabled(false) }
        }
        Button("Activity settings…", systemImage: "gear") {
            SettingsLink.open(.trust, tab: "trust.activity_capture")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var approvalNotificationTask: Task<Void, Never>?

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let category = notification.request.content.categoryIdentifier
        let info = notification.request.content.userInfo
        let matter = (info["itemId"] as? String) == notification.request.identifier
        guard category == NativeAgentNotificationActions.approvalCategory
                || category == NativeAgentNotificationActions.messageCategory || matter else { return [] }
        return [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = NativeAgentNotificationActions.Response(response)
        if let reply = action.typed() {
            do { try await BannerReplies.shared.take(reply, from: action).value }
            catch { NativeAgentNotifications.post(title: "Your reply didn’t go", body: "I couldn’t save your reply on this Mac. " + error.localizedDescription) }
            return
        }
        await NativeAgentNotificationActions.noteOpened(action)
        do {
            try await ApplicationLifetime.shared.prepare()
            if action.action == UNNotificationDefaultActionIdentifier { try await Self.waitForInitialFaceWindow() }
        } catch { return }
        await NativeAgentNotificationActions.handle(action)
    }

    static let residentIOSChatClient = NativeAgentEngine.live.chatClient(
        profile: .ios
    )
}

typealias MemoryRecord = NativeAgentShared.MemoryRecord
typealias MultimodalAttachment = NativeAgentShared.MultimodalAttachment

extension NativeAgentEnginePorts {
    static func mounted(dataRoot: URL) -> Self {
        Task {
            await AgentContactHealth.shared.installGrokVerifier(dataRoot: dataRoot) { peer in
                let credential = try GrokLinkCredential.read(peer: peer)
                guard credential.webhookComplete else {
                    throw ToolFailureError("Grok Bot's webhook address and key are not saved. Connect Grok Bot again for its setup steps.",
                        effects: .none)
                }
            }
        }
        return Self(
            backgroundWork: AppBackgroundWorkHost(),
            connectorStatus: AppConnectorStatusPlatform(),
            deviceSyncPlatform: AppDeviceSyncPlatform(),
            macIntegration: MacIntegrationDeliveryActions(),
            a2aPushConfiguration: { peer in
                let port = ClaudeBridgeRuntime.shared.activePort
                guard port != 0 else {
                    throw ToolFailureError("The local A2A callback receiver is not listening. No message was sent.", effects: .none,
                        owner: "NativeAgent bridge listener", tap: "Open NativeAgent",
                        code: "agent_callback_receiver_unavailable",
                        instruction: "Repair the bridge listener before sending to this local webhook-capable contact.")
                }
                guard let secret = try AgentPeerCredentials.read(peerID: peer.id) else {
                    throw ToolFailureError(AgentPeerCredentials.unavailableDetail, effects: .none,
                        owner: "Keychain peer:" + peer.id, tap: "Agents → \(peer.name) → Connect",
                        code: "agent_callback_credential_missing", instruction: "Restore this contact's confirmed missing credential before sending.")
                }
                return .object(["url": .string("http://127.0.0.1:\(port)/a2a/notifications"),
                    "authentication": .object(["scheme": .string("Bearer"), "credentials": .string(secret)])])
            },
            completionSender: { EngineAgentBridgeCompletionSender(engine: $1, router: { .shared }, dataRoot: $0) },
            standingBotQueue: BotRunQueue(dataRoot: dataRoot),
            appTools: { AppToolExecutor(interactions: $2.interactions, securityCenter: $0, enforceAutonomySecurity: $1, agentJobs: $2.agentJobs) },
            browserRoutes: .app,
            connectorActions: { AppConnectorActionPlatform(engine: $0) },
            interactionPlatform: { AppInlineInteractionPlatformPort(engine: $0) },
            chatPlatform: ChatToolPlatformPort(
                grok: { plan, root, surface, turn, parts in
                    await GrokBotConnection.perform(turn: turn, plan: plan, dataRoot: root, surface: surface, parts: parts)
                },
                desktopChat: { plan, root, turn, mac, conversation in
                    await DesktopChatRoute.perform(turn: turn, mac: mac, conversation: conversation,
                        plan: plan, dataRoot: root)
                },
                desktop: { plan, inner, surface, turn, work, mac, conversation, parts in
                    await NativeAgentEngine.live.agents.desktop.run(
                        turn: turn, work: work, mac: mac, plan: plan, inner: inner, surface: surface, conversation: conversation, parts: parts)
                }
            )
        )
    }
}

private struct AppDeviceSyncPlatform: EngineDeviceSyncPlatform {
    @MainActor func runMacControl(path: String, bodyData: Data, turn: Turn, context: MacOperationContext) async throws -> JSONValue {
        try await TrustCenterMacControlPolicyProvider.run(path: path, bodyData: bodyData,
            dataRoot: PersistenceCore.defaultDataRoot(), turn: turn, context: context)
    }
}

extension ClaudeBridgeRuntime {
    static let shared: ClaudeBridgeRuntime = NativeAgentEngine.makeAgentBridge(engine: { .live })
}

extension AttentionRouter {
    static let shared: AttentionRouter = {
        let router = AttentionRouter(delivery: .engineDelivery(phone: { userInfo in
            try await NativeAgentEngine.liveDeviceSync.relay.sendNotification(userInfo: userInfo)
        }, isOnPhone: { NativeAgentEngine.liveDeviceSync.isShowing($0) },
           phoneTouched: { NativeAgentEngine.liveDeviceSync.phoneTouched },
           phoneReturned: { NativeAgentEngine.liveDeviceSync.phoneReturned },
           withdraw: { try await NativeAgentEngine.liveDeviceSync.tellPhone($0) }))
        let root = PersistenceCore.defaultDataRoot()
        let sources = deliverySources(root)
        NativeAgentNotifications.keepDeliveryWatch(Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await router.watch() }
                group.addTask {
                    await releaseDelivery("launch", router: router)
                    guard !Task.isCancelled else { return }
                    for await up in NetworkSense.changes where up {
                        guard !Task.isCancelled else { return }
                        await releaseDelivery("network", router: router)
                    }
                }
                for source in sources {
                    group.addTask { await source.watch(router) }
                }
                await group.waitForAll()
            }
        })
        return router
    }()

    @concurrent nonisolated private static func releaseDelivery(_ phase: String, router: AttentionRouter) async {
        do { _ = try await router.release(retrying: true) }
        catch is CancellationError { return }
        catch { logDeliveryFailure(phase, error) }
    }

    nonisolated private static func logDeliveryFailure(_ phase: String, _ error: any Error) {
        ModuleLog.app("[delivery] what was held was not released on %@; it stays held on its own row: %@", phase,
                      TurnSecretRedactor.redactDisplayText(error.localizedDescription))
    }

    private struct DeliverySource: Sendable {
        let name: String
        let events: AsyncStream<Void>
        let read: @Sendable () throws -> JSONValue

        init(_ name: String, path: URL? = nil, read: @escaping @Sendable () throws -> JSONValue) {
            self.name = name
            self.read = read
            events = EventDeadlinePhysiology.storeAndFileEvents(paths: path.map { [$0] } ?? [],
                notifications: path == nil ? [UserDefaults.didChangeNotification] : [])
        }

        @concurrent func watch(_ router: AttentionRouter) async {
            var previous: JSONValue?
            do { previous = try read() }
            catch { report(error) }
            for await _ in events {
                guard !Task.isCancelled else { return }
                do {
                    let current = try read()
                    guard previous != current else { continue }
                    previous = current
                    await AttentionRouter.releaseDelivery(name, router: router)
                } catch is CancellationError { return }
                catch {
                    if previous != nil { report(error) }
                    previous = nil
                }
            }
        }

        private func report(_ error: Error) {
            ModuleLog.app("[delivery] %@ configuration unavailable: %@", name,
                TurnSecretRedactor.redactDisplayText(error.localizedDescription))
        }
    }

    nonisolated private static func deliverySources(_ root: URL) -> [DeliverySource] {
        let tokens = root.appendingPathComponent("notifications/push_tokens.json")
        let pairing = root.appendingPathComponent("paired_phones.json")
        return [
            DeliverySource("push", path: tokens) {
                let data: Data
                do { data = try Data(contentsOf: tokens) }
                catch CocoaError.fileReadNoSuchFile { return .object([:]) }
                guard case .object(let registrations) = try JSONValue.parse(data) else { throw CocoaError(.fileReadCorruptFile) }
                return .object(try registrations.mapValues { value in
                    guard case .object(let fields) = value else { throw CocoaError(.fileReadCorruptFile) }
                    return .object(fields.filter { ["token", "deviceId", "environment", "bundleId", "pairedDeviceID"].contains($0.key) })
                })
            },
            DeliverySource("pairing", path: pairing) {
                .array(try PairedPhoneAuthority.deliveryIDs(at: pairing).map(JSONValue.string))
            },
            DeliverySource("Telegram", path: root.appendingPathComponent("telegram/config.json")) {
                let fields = try TelegramConfig.validateSavedConfiguration(dataRoot: root) ?? [:]
                return .object(fields.filter { ["enabled", "allowed_chat_ids", "allowed_user_ids", "bot_token_keychain_ref"].contains($0.key) })
            },
            DeliverySource("Slack", path: TransportAllowlist.slackMetadataPath(dataRoot: root)) {
                let fields = try SlackCredentials.metadata(dataRoot: root)
                _ = try TransportAllowlist.slackPolicy(fields: fields)
                return .object(fields.filter { [SlackCredentials.referenceField, SlackCredentials.generationField,
                    "allowed_channel_ids", "allowed_user_ids", "team_id", "user_id", "socket_mode_enabled"].contains($0.key) })
            },
            DeliverySource("notifications") {
                .array([.bool(NotificationChannelPreference.push()), .bool(NotificationChannelPreference.inApp()),
                        .bool(NotificationChannelPreference.telegram())])
            },
        ]
    }
}
