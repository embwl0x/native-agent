import MacNerves
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import MindCore
// Blueprint: | `ActionRuntime.swift` | Dispatcher dependencies and root-bound memory |

final class ActionRuntime: Sendable {
    let allowsCanonicalBodyTools: Bool
    var usesCanonicalBody: Bool { allowsCanonicalBodyTools }

    let dataRoot: URL
    let bodyField: BodyField?
    let jobStore: AgentJobStore
    let dotTransport: ChatGPTDotIPCTransport?
    let pageReader: ResearchClient
    let standingBotRunner: BotRunner?
    let standingBotRunEnqueue: (@Sendable (UUID, String?, Turn, Set<UUID>) throws -> BotRunReceipt)?
    private let memoryOwner: Mutex<MemoryStore?>
    var memoryV2: MemoryStore {
        get throws {
            try memoryOwner.withLock { owner in
                if let owner { return owner }
                let storage: MemoryStorage
                do {
                    storage = try MemoryStorage(dataRoot: dataRoot)
                } catch {
                    throw MemoryStorageError.databaseUnavailable(error.localizedDescription).failure
                }
                let opened = MemoryStore(embedder: ManagedEmbeddingProvider(dataRoot: dataRoot), storage: storage)
                owner = opened
                return opened
            }
        }
    }
    let knowledgeGraphPath: URL
    let providerLifecycleObserver: (any LLMCallLifecycleObserving)?
    let studioJournalBus: StudioJournalCognitiveBus?
    public let macIntegrationBridge: (any ChatMacIntegrationToolBridge)?
    let macIntegrationPermissionStore: MacIntegrationPermissionStore
    let agentBridgeConfigRoot: URL?
    let a2aPushConfiguration: (@Sendable (AgentPeerContact) async throws -> JSONValue)?
    var rootForRead: URL { dataRoot.deletingLastPathComponent().standardizedFileURL }

    init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        bodyField: BodyField? = nil,
        allowProcessGlobalTools: Bool = true,
        dotTransport: ChatGPTDotIPCTransport? = nil,
        jobStore: AgentJobStore? = nil,
        providerLifecycleObserver: (any LLMCallLifecycleObserving)? = nil,
        studioJournalBus: StudioJournalCognitiveBus? = nil,
        macIntegrationBridge: (any ChatMacIntegrationToolBridge)? = nil,
        macIntegrationPermissionStore: MacIntegrationPermissionStore? = nil,
        agentBridgeConfigRoot: URL? = nil,
        a2aPushConfiguration: (@Sendable (AgentPeerContact) async throws -> JSONValue)? = nil,
        standingBotRunEnqueue: (@Sendable (UUID, String?, Turn, Set<UUID>) throws -> BotRunReceipt)? = nil,
        standingBotRunner: BotRunner? = nil
    ) {
        self.dataRoot = dataRoot
        self.bodyField = bodyField
        self.jobStore = jobStore ?? AgentJobStore(dataRoot: dataRoot)
        self.dotTransport = dotTransport
        self.pageReader = ResearchClient(dataRoot: dataRoot)
        self.standingBotRunEnqueue = standingBotRunEnqueue
        self.standingBotRunner = standingBotRunner
        self.memoryOwner = Mutex(MemoryStore.usesDefaultDataRoot(dataRoot) ? .shared : nil)
        self.knowledgeGraphPath = DataRootPaths.memoryDatabase(in: dataRoot)
        self.allowsCanonicalBodyTools = allowProcessGlobalTools
        self.providerLifecycleObserver = providerLifecycleObserver
        self.studioJournalBus = studioJournalBus
        self.macIntegrationBridge = macIntegrationBridge
        self.macIntegrationPermissionStore = macIntegrationPermissionStore
            ?? (dataRoot == PersistenceCore.defaultDataRoot()
                ? .shared
                : MacIntegrationPermissionStore(dataRoot: dataRoot))
        self.agentBridgeConfigRoot = agentBridgeConfigRoot ?? InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot)
        self.a2aPushConfiguration = a2aPushConfiguration
    }

}
