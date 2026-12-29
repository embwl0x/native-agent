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

public final class AppToolExecutor: Sendable {
    let interactions: InlineInteractionCoordinator
    let actionExecution: AppActionExecution
    public let chrome: @Sendable () -> ChromeControlRuntime
    public let motorActionObserver: @Sendable (MotorActionReadModel) async -> Void
    public let quietHost: @MainActor @Sendable () -> (any QuietToolHost)?
    public let presentation: any QuietToolPresentationPort
    private let bindPresentation: (@MainActor @Sendable (Turn) throws -> AppToolPresentationBinding?)?
    var actionIndex: MemoryStore {
        get async { await Self.memoryOwner(dataRoot: securityCenter.dataRoot) }
    }
    let agentJobs: AgentJobService
    public let securityCenter: SecurityCenter
    public let enforceAutonomySecurity: Bool
    public let browserActionRunner: @Sendable (String, Bool, [String: JSONValue], Turn, AppActionExecution) async throws -> JSONValue
    private let mobileNotificationSender: @Sendable (NotificationDefaults.Note, [String: String], Turn) async throws -> AttentionOutcome
    let macNotificationSender: @Sendable (NotificationDefaults.Note, Turn) async throws
        -> NativeAgentNotificationPostResult
    let macIntegrationPermissionStore: MacIntegrationPermissionStore
    let doctorStatusProvider: @Sendable (_ repair: Bool?, _ checkID: String?, _ turn: Turn) async throws -> JSONValue
    let telegramStatusProvider: @Sendable () async throws -> JSONValue
    private let humanConversationReplyHandler: @Sendable ([String: JSONValue], Turn) async throws -> JSONValue
    let proactiveSpeechClient: @Sendable (URL) -> TurnRunner
    let attention: @Sendable () -> AttentionRouter

    public init(
        interactions: InlineInteractionCoordinator,
        securityCenter: SecurityCenter,
        agentJobs: AgentJobService,
        enforceAutonomySecurity: Bool,
        browserActionRunner: @escaping @Sendable (String, Bool, [String: JSONValue], Turn, AppActionExecution) async throws -> JSONValue,
        chrome: @escaping @Sendable () -> ChromeControlRuntime,
        motorActionObserver: @escaping @Sendable (MotorActionReadModel) async -> Void,
        mobileNotificationSender: @escaping @Sendable (NotificationDefaults.Note, [String: String], Turn) async throws -> AttentionOutcome,
        macNotificationSender: @escaping @Sendable (NotificationDefaults.Note, Turn) async throws
            -> NativeAgentNotificationPostResult,
        macIntegrationPermissionStore: MacIntegrationPermissionStore,
        doctorStatusProvider: @escaping @Sendable (_ repair: Bool?, _ checkID: String?, _ turn: Turn) async throws -> JSONValue,
        telegramStatusProvider: @escaping @Sendable () async throws -> JSONValue,
        humanConversationReplyHandler: @escaping @Sendable ([String: JSONValue], Turn) async throws -> JSONValue,
        proactiveSpeechClient: @escaping @Sendable (URL) -> TurnRunner,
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
            await memory.installActionIndex(paths: paths,
                notifications: [AbilityStore.DidChange.name, BotRunQueue.DidChange.name, PageCatalogPublished.name]) {
                    let pages = try await pages()
                    let inventory = try await AppActions.inventory(dataRoot: root, turn: nil)
                    let known = try AppActions.actionNames(dataRoot: root)
                    return AppActions.actionTexts(AppActions.discoveryActions(inventory.actions), pages: pages, known: known)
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

    static func doorReadOnly(_ input: [String: JSONValue], turn: Turn?, dataRoot: URL? = nil,
                             visible: [String: JSONValue]? = nil) throws -> [String: JSONValue]? {
        let seed = try AppActions.seedActions
        guard input["__undo_receipt"] == nil,
              input["script"] == nil || input["script"] == .null || input["script"] == .string("") else { return nil }
        if let actions = input["actions"], actions != .null {
            let base = input.filter { !["actions", "say"].contains($0.key) && $0.value != .null }
            guard case .array(let entries) = actions,
                  base.keys.allSatisfy({ $0.hasPrefix("__") || ["preview", "expected_version", "because", "find", "step"].contains($0) }),
                  doorManyMalformed(entries) == nil else { return nil }
            var reads: [JSONValue] = []
            for entry in entries {
                guard case .object(let fields) = entry else { return nil }
                let id = JSONValue.trimmedScalarTextOrEmpty(fields["action"])
                guard id.isEmpty || AppActions.action(id, in: seed) != nil,
                      let step = try? doorBatchCall(fields),
                      let read = try doorReadOnly(step, turn: turn, dataRoot: dataRoot, visible: visible) else { return nil }
                reads.append(.object(fields.merging(read) { _, read in read }))
            }
            return input.merging(["actions": .array(reads)]) { _, reads in reads }
        }
        let call = ToolNameAliases.doorCall("app", input)
        let action = JSONValue.trimmedScalarTextOrEmpty(call["action"])
        if !action.isEmpty {
            let root = dataRoot ?? turn?.dataRoot ?? PersistenceCore.defaultDataRoot()
            guard let named = try AppActions.action(action, dataRoot: root, turn: turn) else { return nil }
            if named.read { return named.readOnly(args: [:]) ? input : nil }
            let schema = try named.arguments.projection(named).schema
            let args = try AppActions.boundArguments(named, call["args"]?.objectValue ?? [:], schema: schema).args
            let bound = normalizedBoundArguments(named, args, schema: schema, recordShims: false)
            return named.readOnly(args: bound) ? input : nil
        }
        guard input.keys.allSatisfy({ $0.hasPrefix("__") || ToolNameAliases.appDoorKeys.contains($0) }),
              input["page"]?.objectValue == nil, input["item"]?.objectValue == nil else { return nil }
        let place = AppDoorNames.place(page: JSONValue.trimmedScalarTextOrEmpty(input["page"]), item: JSONValue.trimmedScalarTextOrEmpty(input["item"]))
        var address = input
        address["page"] = .string(place.page)
        address["item"] = place.item.isEmpty ? nil : .string(place.item)
        guard place.page == "visible" else { return opensHomeItem(address) ? nil : input }
        guard input["action"] == nil else { return nil }
        guard let resolved = doorVisibleInput(address, visible: visible) else {
            return input[doorScriptKey] == .bool(true) ? input : nil
        }
        return try doorReadOnly(resolved, turn: turn, dataRoot: dataRoot)
    }

    static func bindDeclarations() {
        let actions = Result { try Dictionary(uniqueKeysWithValues: AppActions.seedActions.map { ($0.id, $0.binding) }) }
        AppActionBinding.bind(actions: actions) { name in
            if let core = ToolDispatcher.nativeToolDescriptors[name] { return core }
            guard buckets[name] != nil else { return nil }
            return sharedDescriptorsByName[name]
        }
    }

    public static let notificationToolNames = ["mac_notify", "mobile_notify"]
    public static let browserToolNames = appToolSchemas(includeDoor: false)
        .map(\.name).filter { $0.hasPrefix("browser.") }
    package static let buckets: [String: ChatToolCatalogBucket] = Dictionary(uniqueKeysWithValues:
        browserToolNames.map { ($0, .browser) } + [("chat_reply", .core)] + doorToolNames.map { ($0, .alwaysOn) })

    public var descriptors: [ToolDescriptor] { Self.sharedDescriptors }
    private static let sharedDescriptors = appToolSchemas().compactMap { schema in
        buckets[schema.name].map { ToolDescriptor(schema: schema, bucket: $0) }
    }.sorted { $0.name < $1.name }
    static let sharedDescriptorsByName: [String: ToolDescriptor] = {
        let native = ToolDispatcher.nativeCanonicalToolNames
        precondition(Set(sharedDescriptors.map(\.name)).isDisjoint(with: native),
                     "Contributed tools must not shadow Core tools; declare replacements instead.")
        precondition(replacements.isSubset(of: native), "Only registered Core tools can be replaced.")
        let descriptors = sharedDescriptors + replacements.compactMap { ToolDispatcher.nativeToolDescriptors[$0] }
        return Dictionary(uniqueKeysWithValues: descriptors.map { ($0.name, $0) })
    }()

    private static let replacements = Set(notificationToolNames)
    public var replacesCoreTools: Set<String> { Self.replacements }

    public func execute(tool: String, input: [String: JSONValue], surface: String, turn: Turn,
        execution: AppActionExecution) async throws -> JSONValue {
        if let bindPresentation, let binding = try await bindPresentation(turn) {
            return try await AppToolExecutor(copying: self, execution: execution, binding: binding)
                .execute(tool: tool, input: input, surface: surface, turn: turn, execution: execution)
        }
        switch tool {
        case "mobile_notify", "mac_notify":
            guard let access = ToolDispatcher.macIntegrationAccess(forTool: tool) else {
                throw ToolFailureError("Mac integration action has no permission declaration: \(tool)", effects: .none)
            }
            let allowed = try await macIntegrationPermissionStore.allows(access.integration, mode: access.mode)
            guard allowed else {
                return try await ToolDispatcher.macIntegrationDeniedEnvelope(
                    invocation: execution.invocation, integration: access.integration, mode: access.mode, store: macIntegrationPermissionStore)
            }
            if tool == "mobile_notify" {
                return try await Self.mobileNotify(input: input, surface: surface, toolName: "mobile.notify", turn: turn, sender: mobileNotificationSender)
            }
            return try await runMacNotify(input: input, turn: turn)
        case "browser.chrome_hand_over":
            return try await handOverChromeTab(input: input, surface: surface, turn: turn, execution: execution)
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
