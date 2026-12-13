import Foundation
import MindCore
import MacNerves
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import ProviderRouting

// Blueprint: | `ChatOrchestrationClient+Factories.swift` | `makeChatOrchestrationClient`; `makeGatedToolDispatchClient`; Shared canonical gated construction |


public func makeChatOrchestrationClient(
    tools: any ToolDispatchClient,
    jobStore: AgentJobStore,
    bodyField: BodyField?,
    dataRoot: URL = PersistenceCore.defaultDataRoot(),
    sessionDelivery: SessionTurnDelivery.Resolver?,
    pages: PartFaces?,
    liveTurns: ChatLiveTap?,
    continuationCapabilityProfile: String? = nil,
    providersRoot: URL? = nil,
    approvalFiler: (any ApprovalFiler)? = nil,
    cognitiveRuntime: (any CognitiveRuntimeProviding)? = nil,
    providerLifecycleObserver: (any LLMCallLifecycleObserving)? = nil,
    modelCallObserver: TurnPresentationModelCall.Observer? = nil,
    contextFlow: (any ContextTurnPreparing)? = nil,
    memoryAtomTranslator: (@Sendable (String) -> ContextAtomID?)? = nil,
    clock: @escaping @Sendable () -> Date = { Date() }
) -> TurnRunner {
    let persona = dataRoot.standardizedFileURL
        == PersistenceCore.defaultDataRoot().standardizedFileURL
        ? PersonaEngine(dataRoot: dataRoot)
        : PersonaEngine.isolated(dataRoot: dataRoot)
    let router = ProviderRouter(dataRoot: providersRoot ?? dataRoot)
    let llm = makeResidentProviderLLMClient(dataRoot: dataRoot, providersRoot: providersRoot,
        router: router, lifecycleObserver: providerLifecycleObserver, modelCallObserver: modelCallObserver)
    let recaller = makeChatMemoryRecaller(dataRoot: dataRoot)
    let promoter = makeChatMemoryPromoter(dataRoot: dataRoot)
    let turnTraceBus = makeChatTurnTraceBus(dataRoot: dataRoot)
    let engine = TurnEngine(
        persona: persona,
        memory: recaller,
        router: router,
        tools: tools,
        pages: pages,
        jobStore: jobStore, bodyField: bodyField,
        clock: clock,
        remPinsDataRoot: dataRoot,
        memoryPromoter: promoter,
        turnTraceBus: turnTraceBus,
        contextFlow: contextFlow,
        cognitiveRuntime: cognitiveRuntime,
        memoryAtomTranslator: memoryAtomTranslator
    )
    return TurnRunner(
        engine: engine,
        tools: tools,
        llm: llm,
        history: SessionHistoryReader(dataRoot: dataRoot),
        dataRoot: dataRoot,
        sessionDelivery: sessionDelivery,
        liveTurns: liveTurns,
        turnTraceBus: turnTraceBus,
        approvalFiler: approvalFiler,
        continuationCapabilityProfile: continuationCapabilityProfile,
        cognitiveRuntime: cognitiveRuntime,
        providerLifecycleObserverInstalled: providerLifecycleObserver != nil,
        clock: clock
    )
}

public func makeGatedToolDispatchClient(
    tools: any ToolDispatchClient,
    jobStore: AgentJobStore,
    fileAccess: String = "read_only",
    approvalFiler: (any ApprovalFiler)? = nil,
    approvalTimeoutSeconds: Double = 30,
    dataRoot: URL = PersistenceCore.defaultDataRoot(),
    verifiedSessionId: String? = nil,
    approvedReplay: ApprovedChatToolReplay? = nil,
    tracePeerTurn: Bool = false,
    conversation: AgentConversationContext? = nil,
    work: ChatTurnWork = .init()
) -> DoorPipeline {
    let policy = DoorPolicy(fileAccess: fileAccess, approvalFiler: approvalFiler, approvalTimeoutSeconds: approvalTimeoutSeconds,
        verifiedSessionId: verifiedSessionId, approvedReplay: approvedReplay, traceOnlyAbilities: !tracePeerTurn, work: work,
        surfaceProfile: conversation.map(DoorPolicy.SurfaceProfile.contact) ?? .ordinary, includeAppOwnedTools: tools.includeAppOwnedTools)
    return DoorPipeline(policy: policy, endpoint: tools, jobStore: jobStore, securityCenter: SecurityCenter(dataRoot: dataRoot),
        gate: AutonomyGate(approvalFiler: approvalFiler), injectionApprovalVerifier: ApprovalInboxInjectionApprovalVerifier(dataRoot: dataRoot),
        approvedReplayVerifier: ApprovalInboxApprovedReplayVerifier(inbox: ApprovalInbox(root: dataRoot), canonicalTool: ToolNameAliases.canonical))
}

func makeChatMemoryRecaller(dataRoot: URL) -> MemoryRecaller {
    MemoryRecaller(
        memory: MemoryStore.resolvedOwner(dataRoot: dataRoot)
    )
}

func makeChatMemoryPromoter(dataRoot: URL) -> AdaptiveMemoryPromoter? {
    MemoryStore.usesDefaultDataRoot(dataRoot)
        ? .shared
        : nil
}

func makeChatTurnTraceBus(dataRoot: URL) -> TurnTraceBus {
    dataRoot == PersistenceCore.defaultDataRoot()
        ? .shared
        : TurnTraceBus(persistLane: TurnTracePersistLane(dataRootOverride: dataRoot))
}
