import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import MindCore
import ProviderRouting
import MacNerves
// Blueprint: | `TurnEngine.swift` | TurnEngine actor dependencies and retained task lifetimes |
public actor TurnEngine {
    internal let persona: PersonaEngine
    let memory: MemoryRecaller?
    let router: ProviderRouter
    internal let tools: any ToolDispatchClient
    let jobStore: AgentJobStore
    let bodyField: BodyField?
    let pages: PartFaces?
    let clock: @Sendable () -> Date
    let memoryPromoter: AdaptiveMemoryPromoter?
    let turnTraceBus: TurnTraceBus
    internal let contextFlow: (any ContextTurnPreparing)?
    let remPinsDataRoot: URL?
    internal let cognitiveRuntime: (any CognitiveRuntimeProviding)?
    internal let memoryAtomTranslator: (@Sendable (String) -> ContextAtomID?)?

    var deferredMemoryPromotion: Task<Void, Never>?
    var deferredMemoryPromotionID: UUID?
    var afterReplyFlights: [UUID: Task<Void, Never>] = [:]

    public init(
        persona: PersonaEngine,
        memory: MemoryRecaller?,
        router: ProviderRouter,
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
