import SenseCore
import MacNerves
import PersistenceCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
import ProviderRouting
// Blueprint: | `AppToolExecutor.swift` | Composition, presentation binding and platform entry |

/// Platform executors share the engine's lazy catalog; independent catalogs or load state would drift.
public final class AppToolExecutor: Sendable {
    let interactions: InlineInteractionCoordinator
    let actionExecution: AppActionExecution
    public let chrome: @Sendable () -> ChromeControlRuntime
    public let motorActionObserver: @Sendable (MotorActionReadModel) async -> Void
    public let quietHost: @MainActor @Sendable () -> (any QuietToolHost)?
    public let presentation: any QuietToolPresentationPort
    private let bindPresentation: (@MainActor @Sendable (Turn) throws -> AppToolPresentationBinding?)?
    var actionIndex: SwiftNativeMemoryV2 {
        get async { await Self.memoryOwner(dataRoot: securityCenter.dataRoot) }
    }
    let agentJobs: AgentJobService
    public let securityCenter: SwiftNativeSecurityCenter
    public let enforceAutonomySecurity: Bool
    public let browserActionRunner: @Sendable (String, Bool, [String: JSONValue], Turn, AppActionExecution) async throws -> JSONValue
    private let mobileNotificationSender: @Sendable (NativeAgentNotificationDefaults.Note, [String: String], Turn) async throws -> AttentionOutcome
    let macNotificationSender: @Sendable (NativeAgentNotificationDefaults.Note, Turn) async throws
        -> NativeAgentNotificationPostResult
    let macIntegrationPermissionStore: MacIntegrationPermissionStore
    let doctorStatusProvider: @Sendable (_ repair: Bool?, _ checkID: String?, _ turn: Turn) async throws -> JSONValue
    let telegramStatusProvider: @Sendable () async throws -> JSONValue
    private let humanConversationReplyHandler: @Sendable ([String: JSONValue], Turn) async throws -> JSONValue
    let proactiveSpeechClient: @Sendable (URL) -> SwiftNativeChatOrchestrationClient
    let attention: @Sendable () -> AttentionRouter

    public init(
        interactions: InlineInteractionCoordinator,
        securityCenter: SwiftNativeSecurityCenter,
        agentJobs: AgentJobService,
        enforceAutonomySecurity: Bool,
        browserActionRunner: @escaping @Sendable (String, Bool, [String: JSONValue], Turn, AppActionExecution) async throws -> JSONValue,
        chrome: @escaping @Sendable () -> ChromeControlRuntime,
        motorActionObserver: @escaping @Sendable (MotorActionReadModel) async -> Void,
        mobileNotificationSender: @escaping @Sendable (NativeAgentNotificationDefaults.Note, [String: String], Turn) async throws -> AttentionOutcome,
        macNotificationSender: @escaping @Sendable (NativeAgentNotificationDefaults.Note, Turn) async throws
            -> NativeAgentNotificationPostResult,
        macIntegrationPermissionStore: MacIntegrationPermissionStore,
        doctorStatusProvider: @escaping @Sendable (_ repair: Bool?, _ checkID: String?, _ turn: Turn) async throws -> JSONValue,
        telegramStatusProvider: @escaping @Sendable () async throws -> JSONValue,
        humanConversationReplyHandler: @escaping @Sendable ([String: JSONValue], Turn) async throws -> JSONValue,
        proactiveSpeechClient: @escaping @Sendable (URL) -> SwiftNativeChatOrchestrationClient,
        attention: @escaping @Sendable () -> AttentionRouter,
        quietHost: @escaping @MainActor @Sendable () -> (any QuietToolHost)?,
        presentation: any QuietToolPresentationPort,
        actionExecution: AppActionExecution,
        bindPresentation: (@MainActor @Sendable (Turn) throws -> AppToolPresentationBinding?)? = nil
    ) {
        self.interactions = interactions
        self.actionExecution = actionExecution
        self.agentJobs = agentJobs
        self.securityCenter = securityCenter
        self.enforceAutonomySecurity = enforceAutonomySecurity
        self.browserActionRunner = browserActionRunner
        self.chrome = chrome
        self.motorActionObserver = motorActionObserver
        self.mobileNotificationSender = mobileNotificationSender
        self.macNotificationSender = macNotificationSender
        self.macIntegrationPermissionStore = macIntegrationPermissionStore
        self.doctorStatusProvider = doctorStatusProvider
        self.telegramStatusProvider = telegramStatusProvider
        self.humanConversationReplyHandler = humanConversationReplyHandler
        self.proactiveSpeechClient = proactiveSpeechClient
        self.attention = attention
        self.quietHost = quietHost
        self.presentation = presentation
        self.bindPresentation = bindPresentation
        let root = securityCenter.dataRoot
        let pages: @Sendable () async throws -> [String: QuietToolPage] = {
            try await Dictionary(([Self.doorInbox] + presentation.pages).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        Task.detached {
            let memory = await Self.memoryOwner(dataRoot: root)
            let paths = ["agents/peers.json", "config/embeddings.json", "ui/layout.json"]
                .map { root.appendingPathComponent($0) }
                + [defaultPersonaRoot(dataRoot: root).appendingPathComponent("skills/bodies")]
            await memory.installActionIndex(paths: paths,
                notifications: [AbilityStore.DidChange.name, BotRunQueue.DidChange.name, PageCatalogPublished.name]) {
                    // The catalog, never the view of the session whose find asked for this fill: a turn's own actions are embedded with its ask.
                    let pages = try await pages()
                    let inventory = try await AppActions.inventory(dataRoot: root, turn: nil)
                    return try AppActions.actionTexts(AppActions.discoveryActions(inventory.actions), pages: pages, dataRoot: root)
                        + pages.values.map(AppActions.pageText)
                }
        }
    }

    private init(copying owner: AppToolExecutor, execution: AppActionExecution, binding: AppToolPresentationBinding) {
        interactions = owner.interactions
        actionExecution = execution
        chrome = owner.chrome
        motorActionObserver = owner.motorActionObserver
        quietHost = binding.host
        presentation = binding.presentation
        bindPresentation = nil
        agentJobs = owner.agentJobs
        securityCenter = owner.securityCenter
        enforceAutonomySecurity = owner.enforceAutonomySecurity
        browserActionRunner = owner.browserActionRunner
        mobileNotificationSender = owner.mobileNotificationSender
        macNotificationSender = owner.macNotificationSender
        macIntegrationPermissionStore = owner.macIntegrationPermissionStore
        doctorStatusProvider = owner.doctorStatusProvider
        telegramStatusProvider = owner.telegramStatusProvider
        humanConversationReplyHandler = owner.humanConversationReplyHandler
        proactiveSpeechClient = owner.proactiveSpeechClient
        attention = owner.attention
    }

    static func doorReadOnly(_ input: [String: JSONValue], turn: Turn?) throws -> Bool {
        _ = try AppActions.seedActions
        guard input["script"] == nil || input["script"] == .null || input["script"] == .string("") else { return false }
        if case .array(let entries)? = input["actions"], !entries.isEmpty {
            return try entries.allSatisfy { if case .object(let call) = $0 {
                try doorReadOnly(call.filter { !["expect", "as", "cleanup"].contains($0.key) }, turn: turn) } else { false } }
        }
        var input = ToolNameAliases.doorCall("app", input)
        if JSONValue.trimmedScalarTextOrEmpty(input["action"]).isEmpty {
            guard input["page"]?.objectValue == nil, input["item"]?.objectValue == nil else { return false }
            let place = AppDoorNames.place(page: JSONValue.trimmedScalarTextOrEmpty(input["page"]), item: JSONValue.trimmedScalarTextOrEmpty(input["item"]))
            input["page"] = .string(place.page)
            input["item"] = .string(place.item)
        }
        let action = JSONValue.trimmedScalarTextOrEmpty(input["action"])
        if !action.isEmpty {
            let args: [String: JSONValue] = if case .object(let args)? = input["args"] { args } else { [:] }
            return try AppActions.action(action, dataRoot: turn?.dataRoot ?? PersistenceCore.defaultDataRoot(), turn: turn)?.readOnly(args: args) == true
        }
        return !opensHomeItem(input)
    }

    static func bindDeclarations() {
        let actions = Result { try Dictionary(uniqueKeysWithValues: AppActions.seedActions.map { ($0.id, $0.binding) }) }
        AppActionBinding.bind(actions: actions) { name in
            if let core = SwiftToolDispatcher.nativeToolDescriptors[name] { return core }
            guard buckets[name] != nil else { return nil }
            return sharedDescriptorsByName[name]
        }
    }

    public static let notificationToolNames = ["mac_notify", "mobile_notify"]
    public static let browserToolNames = appToolSchemas(includeDoor: false)
        .map(\.name).filter { $0.hasPrefix("browser.") }
    package static let buckets: [String: ChatToolCatalogBucket] = Dictionary(uniqueKeysWithValues:
        browserToolNames.map { ($0, .browser) } + [("chat_reply", .core)] + doorToolNames.map { ($0, .alwaysOn) })

    /// Immutable schemas are shared because Core reads them on every call. They hold the door's first drawing, since a registered descriptor never
    /// changes; a turn offers the model `modelSchemas`, the door as the agent's hand is now.
    public var descriptors: [ToolDescriptor] { Self.sharedDescriptors }
    private static let sharedDescriptors = appToolSchemas().compactMap { schema in
        buckets[schema.name].map { ToolDescriptor(schema: schema, bucket: $0) }
    }.sorted { $0.name < $1.name }
    private static let sharedDescriptorsByName = Dictionary(uniqueKeysWithValues: sharedDescriptors.map { ($0.name, $0) })

    public var replacesCoreTools: Set<String> { Set(Self.notificationToolNames) }

    public func execute(tool: String, input: [String: JSONValue], surface: String, turn: Turn,
        execution: AppActionExecution) async throws -> JSONValue {
        if let bindPresentation, let binding = try await bindPresentation(turn) {
            return try await AppToolExecutor(copying: self, execution: execution, binding: binding)
                .execute(tool: tool, input: input, surface: surface, turn: turn, execution: execution)
        }
        switch tool {
        case "mobile_notify", "mac_notify":
            guard let access = SwiftToolDispatcher.macIntegrationAccess(forTool: tool) else {
                throw ToolFailureError("Mac integration action has no permission declaration: \(tool)", effects: .none)
            }
            let allowed = try await macIntegrationPermissionStore.allows(access.integration, mode: access.mode)
            guard allowed else {
                return try await SwiftToolDispatcher.macIntegrationDeniedEnvelope(
                    invocation: execution.invocation, integration: access.integration, mode: access.mode, store: macIntegrationPermissionStore)
            }
            if tool == "mobile_notify" {
                return try await Self.mobileNotify(input: input, surface: surface, toolName: "mobile.notify", turn: turn, sender: mobileNotificationSender)
            }
            return try await runMacNotify(input: input, surface: surface, turn: turn)
        case _ where Self.browserToolNames.contains(tool):
            return try await runBrowserTool(actionId: tool, input: input, surface: surface, turn: turn, execution: execution)
        case "chat_reply":
            return try await humanConversationReplyHandler(input, turn)
        case "app":
            return try await runAppDoor(input: input, surface: surface, turn: turn, execution: execution)
        default:
            return .object([
                "status": .string("failed"), "effects": .string("none"), "reason": .string("not_in_dispatch_table"), "tool": .string(tool),
                "detail": .string("\(tool) has no handler in this build, so nothing ran. app {find} shows what is available."),
            ])
        }
    }

    static func skillSteer(surface: String, turn: Turn) -> [String] {
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        return steer.sources + steer.elevated
    }
}
