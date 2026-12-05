import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import MindCore
import ProviderRouting
import MacNerves
// Blueprint: | `SwiftNativeTurnEngine.swift` | SwiftNativeTurnEngine actor dependencies and retained task lifetimes |
public actor SwiftNativeTurnEngine {
    internal let persona: SwiftNativePersonaEngine
    let memory: SwiftNativeMemoryV2Recaller?
    let router: SwiftNativeProviderRouting
    internal let tools: any ToolDispatchClient
    let jobStore: AgentJobStore
    let bodyField: BodyField?
    let pages: PartFaces?
    let clock: @Sendable () -> Date
    let memoryPromoter: AdaptiveMemoryPromoter?
    let turnTraceBus: TurnTraceBus
    internal let contextFlow: (any ContextTurnPreparing)?
    /// Owning runtime root for pins, memory policy and fed-context persistence.
    /// Nil omits root-scoped work; it never redirects a write to the live root.
    let remPinsDataRoot: URL?
    internal let cognitiveRuntime: (any CognitiveRuntimeProviding)?
    /// App-owned memory-record → atom mapping keeps projection owner strings out of core.
    /// Nil drops memory-keyed activation while terms and intent still flow.
    internal let memoryAtomTranslator: (@Sendable (String) -> ContextAtomID?)?

    var deferredMemoryPromotion: Task<Void, Never>?
    var deferredMemoryPromotionID: UUID?
    var afterReplyFlights: [UUID: Task<Void, Never>] = [:]

    public init(
        persona: SwiftNativePersonaEngine,
        memory: SwiftNativeMemoryV2Recaller?,
        router: SwiftNativeProviderRouting,
        tools: any ToolDispatchClient,
        pages: PartFaces?,
        jobStore: AgentJobStore,
        bodyField: BodyField? = nil,
        clock: @escaping @Sendable () -> Date = { Date() },
        remPinsDataRoot: URL? = nil,
        memoryPromoter: AdaptiveMemoryPromoter? = .shared,
        turnTraceBus: TurnTraceBus = .shared,
        contextFlow: (any ContextTurnPreparing)? = nil,
        cognitiveRuntime: (any CognitiveRuntimeProviding)? = nil,
        memoryAtomTranslator: (@Sendable (String) -> ContextAtomID?)? = nil
    ) {
        self.persona = persona
        self.memory = memory
        self.router = router
        self.tools = tools
        self.pages = pages
        self.jobStore = jobStore
        self.bodyField = bodyField
        self.clock = clock
        self.memoryPromoter = memoryPromoter
        self.turnTraceBus = turnTraceBus
        self.remPinsDataRoot = remPinsDataRoot
        self.contextFlow = contextFlow
        self.cognitiveRuntime = cognitiveRuntime
        self.memoryAtomTranslator = memoryAtomTranslator
    }
    func readTurnQuietHours() throws -> TurnQuietHoursWindow? {
        try remPinsDataRoot.flatMap { try TurnQuietHoursWindow.checkedRead(dataRoot: $0) }
    }
}
