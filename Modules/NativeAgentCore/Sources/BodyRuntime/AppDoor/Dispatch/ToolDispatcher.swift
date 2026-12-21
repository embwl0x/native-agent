import SenseCore
import MindCore
import Foundation
import Synchronization
import MacNerves
import NativeAgentCore
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `ToolDispatcher.swift` | Dispatcher construction, checked registry and schemas. Bundled seeds set the class, irreversibility and app switch floors for revisions. |

public struct ToolDispatcher: ToolDispatchClient {
    static let canonicalBodyOnlyToolNames: Set<String> = [
        "restart_app", "image_generate",
    ]

    var allowsCanonicalBodyTools: Bool { runtime.allowsCanonicalBodyTools }
    var dataRoot: URL { runtime.dataRoot }
    var bodyField: BodyField? { runtime.bodyField }
    var jobStore: AgentJobStore { runtime.jobStore }
    var dotTransport: ChatGPTDotIPCTransport? { runtime.dotTransport }
    var pageReader: ResearchClient { runtime.pageReader }
    var standingBotRunner: BotRunner? { runtime.standingBotRunner }
    var standingBotRunEnqueue: (@Sendable (UUID, String?, Turn, Set<UUID>) throws -> BotRunReceipt)? { runtime.standingBotRunEnqueue }
    var memoryV2: MemoryStore { get throws { try runtime.memoryV2 } }
    var knowledgeGraphPath: URL { runtime.knowledgeGraphPath }
    var providerLifecycleObserver: (any LLMCallLifecycleObserving)? { runtime.providerLifecycleObserver }
    var studioJournalBus: StudioJournalCognitiveBus? { runtime.studioJournalBus }
    public var macIntegrationBridge: (any ChatMacIntegrationToolBridge)? { runtime.macIntegrationBridge }
    var macIntegrationPermissionStore: MacIntegrationPermissionStore { runtime.macIntegrationPermissionStore }
    var agentBridgeConfigRoot: URL? { runtime.agentBridgeConfigRoot }
    var a2aPushConfiguration: (@Sendable (AgentPeerContact) async throws -> JSONValue)? { runtime.a2aPushConfiguration }
    var usesCanonicalBody: Bool { runtime.usesCanonicalBody }
    public var includeAppOwnedTools: Bool { appEnvironment?.includeAppOwnedTools ?? usesCanonicalBody }
    var rootForRead: URL { runtime.rootForRead }

    let runtime: ActionRuntime
    let appTools: AppToolExecutor?
    private let executorDescriptors: [String: ToolDescriptor]
    let appEnvironment: AppActionEnvironment?

    public init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        bodyField: BodyField? = nil,
        allowProcessGlobalTools: Bool = true,
        dotTransport: ChatGPTDotIPCTransport? = nil,
        jobStore: AgentJobStore? = nil,
        providerLifecycleObserver: (any LLMCallLifecycleObserving)? = nil,
        studioJournalBus: StudioJournalCognitiveBus? = nil,
        macIntegrationBridge: (any ChatMacIntegrationToolBridge)? = nil,
        macIntegrationPermissionStore: MacIntegrationPermissionStore? = nil,
        appTools: AppToolExecutor? = nil,
        agentBridgeConfigRoot: URL? = nil,
        a2aPushConfiguration: (@Sendable (AgentPeerContact) async throws -> JSONValue)? = nil,
        standingBotRunEnqueue: (@Sendable (UUID, String?, Turn, Set<UUID>) throws -> BotRunReceipt)? = nil,
        standingBotRunner: BotRunner? = nil
    ) {
        self.init(runtime: ActionRuntime(
            dataRoot: dataRoot,
            bodyField: bodyField,
            allowProcessGlobalTools: allowProcessGlobalTools,
            dotTransport: dotTransport,
            jobStore: jobStore,
            providerLifecycleObserver: providerLifecycleObserver,
            studioJournalBus: studioJournalBus,
            macIntegrationBridge: macIntegrationBridge,
            macIntegrationPermissionStore: macIntegrationPermissionStore,
            agentBridgeConfigRoot: agentBridgeConfigRoot,
            a2aPushConfiguration: a2aPushConfiguration,
            standingBotRunEnqueue: standingBotRunEnqueue,
            standingBotRunner: standingBotRunner), appTools: appTools)
    }

    init(runtime: ActionRuntime, appTools: AppToolExecutor?, appEnvironment: AppActionEnvironment? = nil) {
        self.appEnvironment = appEnvironment
        let descriptors = appTools?.descriptors ?? []
        precondition(Set(descriptors.map(\.name)).isDisjoint(with: Self.nativeCanonicalToolNames),
                     "Contributed tools must not shadow Core tools; declare replacements instead.")
        let replacements = appTools?.replacesCoreTools ?? []
        precondition(replacements.isSubset(of: Self.nativeCanonicalToolNames), "Only registered Core tools can be replaced.")
        self.executorDescriptors = Dictionary(uniqueKeysWithValues:
            (descriptors + replacements.compactMap { Self.nativeToolDescriptors[$0] }).map { ($0.name, $0) })
        self.runtime = runtime
        self.appTools = appTools
    }

    public func listAvailableToolSchemas(named names: Set<String>, turn: Turn?, surface: String) async throws -> [LLMToolSchema] {
        if names == ["app"] {
            return try await handSchemas(turn: turn, surface: surface).filter { names.contains($0.name) }
        }
        return try await catalogSnapshot(turn: turn, includeSchemas: true, schemaNames: names, surface: surface).schemas
    }

    public func listAvailableToolSchemas(turn: Turn?, surface: String) async throws -> [LLMToolSchema] {
        try await catalogSnapshot(turn: turn, includeSchemas: true, surface: surface).schemas
    }

    func catalogSnapshot(turn: Turn?, includeSchemas: Bool, schemaNames: Set<String>? = nil, surface: String) async throws -> (names: [String],
        schemas: [LLMToolSchema], access: FullMacToolAccess) {
        let records = try readRegistryRecords()
        let access = try await fullMacToolAccess(turn: turn, surface: surface)
        let activity = await activityCaptureEnabled(turn: turn, surface: surface)
        let builtIn = ActionCatalog.current.ordered.compactMap { action -> LLMToolSchema? in
            let schema = action.schema
            guard schemaNames?.contains(schema.name) != false,
                  usesCanonicalBody || !Self.canonicalBodyOnlyToolNames.contains(schema.name) else { return nil }
            return Self.offers(action.availability, access: access, activity: activity) ? schema : nil
        }
        var names = records.filter { $0.fields["status"] == .string("active") }
            .map(\.id)
            .sorted().filter(Self.isAuthorableToolName)
        var seen = Set(names)
        names.append(contentsOf: (builtIn.map(\.name) + (appTools?.descriptors.map(\.name) ?? []))
            .filter { seen.insert($0).inserted })
        var schemas: [LLMToolSchema] = []
        if includeSchemas {
            let registry = try Self.authoredTools(records: records, named: schemaNames).filter { $0.answer == nil }.map(\.schema)
            let combined = builtIn.map { executorDescriptors[$0.name]?.schema ?? $0 } + registry
            let hand = try await handSchemas(turn: turn, surface: surface, access: access, activity: activity)
            schemas = withContributedSchemas(usesCanonicalBody
                ? combined
                : combined.filter { !Self.canonicalBodyOnlyToolNames.contains($0.name) }, hand: hand, named: schemaNames)
        }
        return (names, schemas, access)
    }

    static func offers(_ availability: ActionDescriptor.Availability, access: FullMacToolAccess, activity: Bool) -> Bool {
        switch availability {
        case .always: true
        case .files: access.fileOpsAllowed
        case .system: access.systemAllowed
        case .accessibility: access.accessibilityAllowed
        case .activity: activity
        }
    }

    func handSchemas(turn: Turn?, surface: String, access: FullMacToolAccess? = nil, activity: Bool? = nil) async throws -> [LLMToolSchema] {
        guard let appTools else { return [] }
        let schemas = appTools.modelSchemas
        guard let pending = AppToolExecutor.Hand.pending else { return schemas }
        let now: (access: FullMacToolAccess, activity: Bool)
        if let access, let activity { now = (access, activity) } else {
            now = try await (fullMacToolAccess(turn: turn, surface: surface), activityCaptureEnabled(turn: turn, surface: surface))
        }
        let offered = pending.filter { tool in
            ActionCatalog.current.tools[tool].map { Self.offers($0.availability, access: now.access, activity: now.activity) } ?? false
        }
        return AppToolExecutor.Hand.settle(pending, offered: offered) ? schemas : appTools.modelSchemas
    }

    private func withContributedSchemas(_ native: [LLMToolSchema], hand: [LLMToolSchema], named names: Set<String>?) -> [LLMToolSchema] {
        guard appTools != nil else { return native }
        precondition(Set(native.map(\.name)).isDisjoint(with: contributedToolNames), "Tool ownership collision in catalog.")
        return native + hand.filter { contributedToolNames.contains($0.name) && names?.contains($0.name) != false }
            .sorted { $0.name < $1.name }
    }

    var contributedToolNames: Set<String> {
        executorOwnedToolNames.subtracting(Self.nativeCanonicalToolNames)
    }

    var executorOwnedToolNames: Set<String> {
        appTools == nil ? [] : Set(executorDescriptors.keys)
    }

    public func listAvailableTools(turn: Turn?, surface: String) async throws -> [String] {
        try await catalogSnapshot(turn: turn, includeSchemas: false, surface: surface).names
    }

    func registryToolRecord(_ tool: String) throws -> [String: JSONValue]? {
        let rows: [ToolRecord]
        switch Self.authoredRegistry(dataRoot: dataRoot) {
        case .success(let read): rows = read
        case .failure(let error):
            throw ToolFailureError("The agent's ability registry did not read (\(error.localizedDescription)), so '\(tool)' could not be looked up. "
                                   + "Nothing ran.",
                                   effects: .none, owner: "abilities")
        }
        for row in rows where row.id == tool { return row.fields }
        return nil
    }

    private func readRegistryRecords() throws -> [ToolRecord] { try Self.authoredRegistry(dataRoot: dataRoot).get() }

    static func authoredRegistry(dataRoot: URL, snapshot: AbilityStore.CatalogSnapshot? = nil) -> Result<[ToolRecord], any Error> {
        do {
            let rows = try AbilityStore(dataRoot: dataRoot).checkedToolRecords(snapshot: snapshot)
            RepairOwed.settle(dataRoot, operation: "abilities.tool_registry", evidence: .init(source: "abilities", id: UUID().uuidString))
            return .success(rows)
        } catch {
            RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .act, operation: "abilities.tool_registry", owner: "abilities",
                           words: "The agent's tool registry did not read (\(error.localizedDescription)); the agent's own tools"
                               + " are not offered until it reads again.")
            return .failure(error)
        }
    }

    static let nativeCanonicalToolNames = Set(nativeToolDescriptors.keys)

    package static let reservedBuiltInNames = nativeCanonicalToolNames.union(alwaysOnCoreNames)

    static let registryReservedNames: Set<String> = reservedBuiltInNames

    public static func isAuthorableToolName(_ id: String) -> Bool {
        !registryReservedNames.contains(id) && AppToolExecutor.buckets[id] == nil
            && CanonicalToolNameDispatcher.canonical(id) == id
    }

    package static func authoredTools(dataRoot: URL) -> [AuthoredTool] {
        switch checkedAuthoredTools(dataRoot: dataRoot) {
        case .success(let tools): return tools
        case .failure: return []
        }
    }

    package static func checkedAuthoredTools(dataRoot: URL) -> Result<[AuthoredTool], any Error> {
        checkedAuthoredCatalog(dataRoot: dataRoot).map(\.tools)
    }

    package struct AuthoredCatalog: Sendable {
        package let tools: [AuthoredTool]
        package let aliases: [String: String]
    }

    package static func checkedAuthoredCatalog(dataRoot: URL) -> Result<AuthoredCatalog, any Error> {
        let store = AbilityStore(dataRoot: dataRoot)
        let revision: [String]
        do { revision = try store.revision() } catch {
            RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .act, operation: "abilities.tool_registry", owner: "abilities",
                           words: """
                               The agent's tool registry's revision did not read (\(error.localizedDescription)); the agent's own tools are not offered \
                               until it reads again.
                               """)
            return .failure(error)
        }
        return checkedAuthoredCatalog(dataRoot: dataRoot, store: store, revision: revision, snapshot: nil)
    }

    package static func checkedAuthoredCatalog(dataRoot: URL, snapshot: AbilityStore.CatalogSnapshot) -> Result<AuthoredCatalog, any Error> {
        let revision: [String]
        do { revision = try snapshot.filesRevisionKeys() } catch {
            RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .act, operation: "abilities.tool_registry", owner: "abilities",
                           words: """
                               The agent's tool registry's revision did not read (\(error.localizedDescription)); the agent's own tools are not offered \
                               until it reads again.
                               """)
            return .failure(error)
        }
        return checkedAuthoredCatalog(dataRoot: dataRoot, store: AbilityStore(dataRoot: dataRoot), revision: revision, snapshot: snapshot)
    }

    private static func checkedAuthoredCatalog(
        dataRoot: URL,
        store: AbilityStore,
        revision: [String],
        snapshot: AbilityStore.CatalogSnapshot?
    ) -> Result<AuthoredCatalog, any Error> {
        let key = (dataRoot.path, revision)
        if let memo = authoredToolsMemo.withLock({ $0 }), memo.key == key { return .success(memo.catalog) }
        return authoredRegistry(dataRoot: dataRoot, snapshot: snapshot).flatMap { records in
            Result {
                var aliases: [String: String] = [:]
                for record in records { aliases[record.id] = record.id }
                let catalog = try AuthoredCatalog(tools: authoredTools(records: records), aliases: aliases)
                let clean = try snapshot?.isClean ?? store.inventory().damaged.isEmpty
                if clean {
                    try store.publishCatalogProjection(revision: revision) {
                        authoredToolsMemo.withLock { $0 = (key, catalog) }
                    }
                }
                return catalog
            }
        }
    }
    private static let authoredToolsMemo = Mutex<(key: (String, [String]), catalog: AuthoredCatalog)?>(nil)

    package struct AuthoredTool: Sendable {
        package let schema: LLMToolSchema
        package let permissions: [String]
        package let actions: [String]
        package let page: String?
        package let action: String?
        package let answer: [String: JSONValue]?
        package let answering: Bool
        package let bundled: Bool
    }

    static func authoredTools(records: [ToolRecord], named names: Set<String>? = nil) throws -> [AuthoredTool] {
        let active = records
            .filter { $0.fields["status"] == .string("active") && $0.fields["disabledBy"] != .string("owner") }
        var tools: [AuthoredTool] = []
        for row in active {
            let id = row.id
            guard names?.contains(id) != false, isAuthorableToolName(id) else { continue }
            guard row.fields["language"] == .string("javascript") else { continue }
            guard row.fields["callable"] == .bool(true) else { continue }
            guard let digest = row.codeFingerprint, !digest.isEmpty,
                  case .object(let admission)? = row.fields["admission"], admission["candidate"] == .string(digest) else { continue }
            guard case .object(let schemaObject)? = row.fields["inputSchema"], schemaObject["type"] == .string("object") else {
                throw ToolFailureError("The admitted ability \(id) has no valid object inputSchema.", effects: .none,
                    owner: "abilities/\(id).js", instruction: "Repair and validate this ability's parameter declaration before offering it as an action.")
            }
            let schemaData = try JSONValue.object(schemaObject).serializedData(pretty: false)
            let page: String? = if case .object(let face)? = row.fields["face"], case .string(let page)? = face["page"] { AbilityStore.facePage(page) } else { nil }
            let action: String? = if case .object(let face)? = row.fields["face"], case .string(let action)? = face["action"] { action } else { nil }
            let permissions = row.permissions ?? []
            let reach = PermissionLaw.reach(ofPermissions: permissions)
            let toolClass = permissions.map(PermissionLaw.permissionClass).max() ?? (schemaObject["readOnly"] == .bool(true) ? .read : .write)
            let answers: [String: JSONValue] = if case .object(let verbs)? = row.fields["answers"] { verbs } else { [:] }
            let bundled = row.validationStatus == "bundled"
            tools.append(AuthoredTool(schema: LLMToolSchema(name: id, toolClass: toolClass, reach: reach,
                                                            capabilities: [.toolCall, .safeRead], description: row.description,
                                                            parametersJSON: schemaData),
                                      permissions: permissions, actions: row.actions ?? [], page: page, action: action, answer: nil,
                                      answering: !answers.isEmpty, bundled: bundled))
            for (verb, entry) in answers.sorted(by: { $0.key < $1.key }) {
                tools.append(try answeredTool(part: id, verb: verb, entry: entry, permissions: permissions, actions: row.actions ?? [], page: page,
                                              reach: reach, bundled: bundled))
            }
        }
        return tools.sorted { ($0.schema.name, $0.action ?? "") < ($1.schema.name, $1.action ?? "") }
    }

    static func answeredTool(part: String, verb: String, entry: JSONValue, permissions: [String], actions: [String], page: String?,
                             reach: ToolReach, bundled: Bool = false) throws -> AuthoredTool {
        guard case .object(let declared) = entry, case .string(let effect)? = declared["class"], case .string(let description)? = declared["description"],
              case .object(var args)? = declared["args"] else {
            throw ToolFailureError("The admitted ability \(part) declares \(verb) without description, class and args.", effects: .none,
                owner: "abilities/\(part).js", instruction: "Repair this ability's answers header before offering its verbs.")
        }
        if args["additionalProperties"] == nil { args["additionalProperties"] = .bool(false) }
        let floor = try shippedAnswerFloor.get()[verb]
        let toolClass = max(try answerClass(effect, part: part, verb: verb), floor?.toolClass ?? .read)
        var answer = declared
        if floor?.irreversible == true { answer["irreversible"] = .bool(true) }
        let gate = (floor?.integration ?? integration(of: permissions)).map { MacIntegrationAccess($0, toolClass == .read ? .read : .write) }
        let effects: CapabilitySet = switch toolClass {
        case .read: []
        case .write: reach == .person ? [.outsideAppDataWrite] : [.appDataWrite]
        case .send: [.externalSend]
        case .destructive: [.destructive]
        }
        let capabilities = toolClass.baseCapabilities.union(effects)
        return AuthoredTool(schema: LLMToolSchema(name: part, toolClass: toolClass, reach: reach, capabilities: capabilities, macIntegration: gate,
                                                  description: description, parametersJSON: try JSONValue.object(args).serializedData(pretty: false)),
                            permissions: permissions, actions: actions, page: page, action: verb, answer: answer, answering: true, bundled: bundled)
    }

    static func answerClass(_ name: String, part: String, verb: String) throws -> ToolClass {
        switch name {
        case "read": return .read
        case "write": return .write
        case "send": return .send
        case "destructive": return .destructive
        default:
            throw ToolFailureError("\(part) declares \(verb) with class \(name); a verb's class is read, write, send or destructive.", effects: .none,
                owner: "abilities/\(part).js", instruction: "Repair this ability's answers header before offering its verbs.")
        }
    }

    static func integration(of permissions: [String]) -> String? {
        let apps = Set(permissions.compactMap { permission -> String? in
            let pieces = permission.split(separator: ":", maxSplits: 1).map(String.init)
            return pieces.count == 2 && ["app_read", "app_write"].contains(pieces[0]) ? MacIntegrationID.owning(appBundleID: pieces[1]) : nil
        })
        return apps.count == 1 ? apps.first : nil
    }

    static let shippedAnswerFloor = Result<[String: (toolClass: ToolClass, irreversible: Bool, integration: String?)], any Error> {
        var floor: [String: (toolClass: ToolClass, irreversible: Bool, integration: String?)] = [:]
        for url in try AbilityStore.seedCatalog() {
            let seed = try AbilityStore.decode(url)
            guard case .object(let verbs)? = seed.part["answers"] else { continue }
            let reach: [String] = if case .object(let scope)? = seed.part["reach"], case .array(let names)? = scope["capabilities"] {
                names.compactMap(\.stringValue)
            } else { [] }
            for (verb, entry) in verbs {
                guard case .object(let declared) = entry, case .string(let name)? = declared["class"] else { continue }
                floor[verb] = (try answerClass(name, part: seed.id, verb: verb), declared["irreversible"] == .bool(true), integration(of: reach))
            }
        }
        return floor
    }
}
