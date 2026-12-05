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
    let pageReader: SwiftNativeResearchClient
    /// Local durable enqueue only: return the accepted request ID after writing, without executing a provider or waiting for a bot run. Supplied by the
    /// runner's app assembly; nil reports unavailable rather than fake success.
    let standingBotRunner: BotRunner?
    let standingBotRunEnqueue: (@Sendable (UUID, String?, Turn, Set<UUID>) throws -> BotRunReceipt)?
    /// Exact semantic-memory owner for this dispatcher body. Alternate roots must never fall through to the process-wide production singleton.
    private let memoryOwner: Mutex<SwiftNativeMemoryV2?>
    var memoryV2: SwiftNativeMemoryV2 {
        get throws {
            try memoryOwner.withLock { owner in
                if let owner { return owner }
                let storage: MemoryStorage
                do {
                    storage = try MemoryStorage(dataRoot: dataRoot)
                } catch {
                    throw MemoryStorageError.databaseUnavailable(error.localizedDescription).failure
                }
                let opened = SwiftNativeMemoryV2(embedder: ManagedEmbeddingProvider(dataRoot: dataRoot), storage: storage)
                owner = opened
                return opened
            }
        }
    }
    let knowledgeGraphPath: URL
    let providerLifecycleObserver: (any LLMCallLifecycleObserving)?
    let studioJournalBus: StudioJournalCognitiveBus?
    public let macIntegrationBridge: (any ChatMacIntegrationToolBridge)?
    /// Permission authority for the Mac integration route. Production uses the shared app-root store; an explicit store keeps a dispatcher assembled for
    /// another root from consulting live permission state.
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
        self.pageReader = SwiftNativeResearchClient(dataRoot: dataRoot)
        self.standingBotRunEnqueue = standingBotRunEnqueue
        self.standingBotRunner = standingBotRunner
        self.memoryOwner = Mutex(SwiftNativeMemoryV2.usesDefaultDataRoot(dataRoot) ? .shared : nil)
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
