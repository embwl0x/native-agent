import SenseCore
import MacNerves
import MindCore
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `TurnStem.swift` | `TurnStem`: one turn's living state, which the stem's stages read and write from the opening to the settlement: its inputs and part, and its mutable state grouped by owner (`Wire`, what goes to the model, with `seeded`/`reseed`; `Owed`, deliveries owed once the model reads them; `Voice`, the agent's words as they stream and are kept, positioned in the log by `retainProse`; `Tally`, the turn's measure); the user's turn is measured as it goes (model rounds, its own calls' tokens, minutes, the longest stretch of one round's calls repeated for `took`) |

final class TurnStem {
    typealias Reminder = (callID: String, text: String, ids: Set<ContextAtomID>, recalled: [RecalledMemory], owner: ContextPreparedTurn, misses: Set<KnowHow.Failure>, reads: Set<String>)
    let surface: String
    let userMessage: String
    let sessionId: String?
    let toolSessionId: String?
    let runId: String?
    let llm: any LLMClient
    let tools: any ToolDispatchClient
    let progress: ToolProgress?
    let onDelivery: (@Sendable () async -> Void)?
    let cancelFlagPath: URL?
    let providerAdmission: (@Sendable () async throws -> Void)?
    let startNs: UInt64
    private(set) var turn: Turn
    let work: ChatTurnWork
    let call: LLMCall
    let partRounds: AbilityRounds
    let toolCallCodec: ToolCallCodec
    let turnBudget: ContextBudgetPolicy.Resolved
    let turnWindowTokens: Int
    let prefixSink: ConversationPrefixTelemetrySink?
    var replacementUserMessageID: String? { turn.rows.replacementUserMessageID ?? wire.resolvedTurnContext.historyReplaySpec?.replacementUserMessageID }
    let requestDispatched: @Sendable () -> Void
    let dataRoot: URL?
    var looks: WorkLooks?
    var ground: Task<String?, Never>?

    var part: TurnProgram
    let wire: Wire
    let owed: Owed
    let voice: Voice
    let tally: Tally

    var routed: Bool { turn[ChatTurnSteering.Speech.self] != nil }

    var quietReturn: Bool {
        routed && part.answered.allSatisfy(\.isWhitespace) && voice.workingCommentaryCharacters == voice.retainedProse.count
    }

    var answered: Bool { voice.answered && !quietReturn }

    final class Wire {
        let attempts: ConversationWire
        var imageRound: LocalToolImage.Round?
        var resolvedTurnContext: TurnContext
        private var seed: ConversationPrefixSeeding.Seed?
        var cortexPrepared: Bool { seed != nil }
        var prefixSeed: ConversationPrefixSeeding.Seed {
            get throws {
                guard let seed else { throw ProviderRoutingError.configurationFailed("The model request has no prepared prefix.") }
                return seed
            }
        }
        var wireSystem: (prompt: String?, segments: SystemPromptSegments?) = (nil, nil)
        var composed: (system: SystemPromptSegments?, tools: [String]?) = (nil, nil)
        var opening: String?
        var ctx: TurnContext
        var providerTools: ProviderToolNameMap
        var bookkeeping = Task<Void, Never> {}
        private var pendingBookkeeping: (@Sendable () -> Task<Void, Never>)?
        var conversation: [LLMMessage] = []
        var restart: String?
        var warm: SessionRequestFit.Warm?

        func keep(prose: String, thoughts: RoundThoughts = .init()) {
            guard prose.contains(where: { !$0.isWhitespace }) else { return }
            conversation.append(LLMMessage(role: .assistant, content: thoughts.message(prose)))
        }

        init(opening: TurnContext, resuming: Bool) {
            attempts = ConversationWire(resuming: resuming)
            resolvedTurnContext = opening
            ctx = opening
            providerTools = ProviderToolNameMap(opening.toolSchemas)
        }

        static func seeded(_ composed: TurnContext, codec: ToolCallCodec) throws -> ConversationPrefixSeeding.Request {
            if composed.systemSegments != nil { return try ConversationPrefixSeeding.request(composed, codec: codec) }
            let seed = ConversationPrefixSeeding.seed(composed)
            let tools = ProviderToolNameMap(seed.context.toolSchemas)
            return .init(seed: seed, system: seed.instructionsTail.isEmpty ? nil : seed.instructionsTail,
                segments: nil, tools: codec.requestTools(tools.schemas))
        }

        func reseed(_ request: ConversationPrefixSeeding.Request, messages: [LLMMessage], afterToolRound: Bool, turn: Turn,
                    prefixSink: ConversationPrefixTelemetrySink?, surface: String, sessionId: String?, runId: String?,
                    replacementUserMessageID: String?, dataRoot remPinsDataRoot: URL?) {
            let prefixSeed = request.seed
            self.seed = prefixSeed
            wireSystem = (request.system, request.segments)
            ctx = prefixSeed.context
            providerTools = ProviderToolNameMap(ctx.toolSchemas)
            conversation = messages
            if afterToolRound { boundPictures(surface: surface, sessionID: sessionId, turn: turn) }
            pendingBookkeeping = {
                let publication = Task {
                    await TurnEngine.recordDispatchBookkeeping(seed: prefixSeed, surface: surface, sessionId: sessionId,
                        runId: runId, userMessageID: replacementUserMessageID, dataRoot: remPinsDataRoot, turn: turn)
                }
                prefixSink?.setPending(publication)
                return Task {
                    let snapshot = await publication.value
                    prefixSink?.set(snapshot)
                }
            }
        }

        var pictures: TurnPictures { TurnPictures(conversation, opening: ctx.imageBlocks) }

        func boundPictures(surface: String, sessionID: String?, turn: Turn) {
            guard seed != nil else { return }
            var bounded = pictures
            bounded.bound()
            settle(bounded, surface: surface, sessionID: sessionID, turn: turn)
        }

        func settle(_ pictures: TurnPictures, surface: String, sessionID: String?, turn: Turn) {
            guard var held = seed else { return }
            pictures.settle(into: &conversation, seed: &held, wire: attempts, surface: surface, sessionID: sessionID, turn: turn)
            seed = held
            ctx.imageBlocks = held.context.imageBlocks
            resolvedTurnContext.imageBlocks = held.context.imageBlocks
        }

        func startBookkeeping() {
            guard let start = pendingBookkeeping else { return }
            pendingBookkeeping = nil
            bookkeeping = start()
        }
    }

    final class Owed {
        var commitInstructionDelivery: (@Sendable () async -> Void)?
        var contextDeliveryOwed = true
        var cognitiveContextDelivered = false
        var steeringOffers: [ChatTurnSteering.Offer] = []
        var replayedArrivals: Set<String>
        var resultsDelivered = 0
        var cameToMindHeld: Set<ContextAtomID> = []
        var missesAnswered: Set<KnowHow.Failure> = []
        var reminders: [Reminder] = []
        let momentsMet = SessionStrand.Met()
        var filesAhead: [ActThings.Ahead] = []
        var filesStanding: [FileStanding] = []
        var filesAsRead: Set<String> = []
        var fileFactsTold: Set<String> = []
        var metBeside: (id: ContextAtomID, words: String, owner: ContextPreparedTurn)?

        init(replayedArrivals: Set<String>) { self.replayedArrivals = replayedArrivals }
    }

    final class Voice {
        var visibleText = ""
        private var openingEnds = 0
        private(set) var answerAsked = false
        var retainedProse = ""
        var workingCommentaryCharacters = 0
        var liveLast: Character?
        var liveBreakOwed = false
        var liveInAuthoredReply = false
        var replyTextSettled = false
        var emittedProviderFirstDelta = false
        var lastMovement: (at: ContinuousClock.Instant, alive: Bool)?

        func movementIsDue(alive: Bool = false) -> Bool {
            lastMovement.map { ContinuousClock.now - $0.at >= .seconds(1) || ($0.alive && !alive) } ?? true
        }

        var answered: Bool { visibleText.dropFirst(openingEnds).contains { !$0.isWhitespace } }

        func awaitAnswer(asked: Bool = false) {
            openingEnds = visibleText.count
            answerAsked = asked
        }
    }

    func retainProse(_ prose: String, commentary: Bool = false) {
        let before = voice.retainedProse.count
        voice.retainedProse = TurnEngine.joinedProse(voice.retainedProse, prose)
        let end = voice.retainedProse.count
        guard end > before else { return }
        if commentary && voice.workingCommentaryCharacters == before { voice.workingCommentaryCharacters = end }
        part.kept(through: end)
    }

    final class Tally {
        var dispatches: [TurnEngineResult.ToolDispatchRecord] = []
        var counters = TurnEngineResult.LoopCounters()
        var previousRoundFailed = false
        var hasToolWork = false
        let spent = LLMCallTraceRecorder.Tally(LLMCallTraceRecorder.Spend())
        var repeated = (calls: [JSONValue](), call: "", count: 0), longest = (call: "", count: 0)
        var providerCallCount = 0
        var providerFailure: String?
        var round: Proposal?
        typealias Proposal = (step: Int, calls: [ParsedToolCall], raw: String, codec: TextMarkerCodec?, boundary: LLMToolBoundaryReason?, thoughts: RoundThoughts)

        init(providerFailure: String?) {
            self.providerFailure = providerFailure
        }
    }

    func hold(_ lessons: Set<String>) { turn.lessons.formUnion(lessons) }

    init(surface: String, userMessage: String, sessionId: String?, toolSessionId: String?, runId: String?,
         llm: any LLMClient, tools: any ToolDispatchClient, progress: ToolProgress?, onDelivery: (@Sendable () async -> Void)?,
         cancelFlagPath: URL?, providerAdmission: (@Sendable () async throws -> Void)?, startNs: UInt64,
         turn: Turn, work: ChatTurnWork, call: LLMCall, partRounds: AbilityRounds, toolCallCodec: ToolCallCodec,
         turnBudget: ContextBudgetPolicy.Resolved, turnWindowTokens: Int, prefixSink: ConversationPrefixTelemetrySink?,
         requestDispatched: @escaping @Sendable () -> Void, dataRoot: URL?,
         part: TurnProgram, wire: Wire, owed: Owed, voice: Voice, tally: Tally) {
        self.surface = surface
        self.userMessage = userMessage
        self.sessionId = sessionId
        self.toolSessionId = toolSessionId
        self.runId = runId
        self.llm = llm
        self.tools = tools
        self.progress = progress
        self.onDelivery = onDelivery
        self.cancelFlagPath = cancelFlagPath
        self.providerAdmission = providerAdmission
        self.startNs = startNs
        self.turn = turn
        self.work = work
        self.call = call
        self.partRounds = partRounds
        self.toolCallCodec = toolCallCodec
        self.turnBudget = turnBudget
        self.turnWindowTokens = turnWindowTokens
        self.prefixSink = prefixSink
        self.requestDispatched = requestDispatched
        self.dataRoot = dataRoot
        self.part = part
        self.wire = wire
        self.owed = owed
        self.voice = voice
        self.tally = tally
        self.turn[SessionStrand.Met.self] = owed.momentsMet
        self.turn[AgentScreen.WorkDelivery.self] = AgentScreen.WorkDelivery()
    }

    func dispatchContext(isolation: isolated (any Actor)? = #isolation) async throws -> TurnContext {
        let context = try await part.context.ensurePrepared()
        if turn.offeredTools == nil { turn.offeredTools = Set(context.toolSchemas.map(\.name)) }
        return context
    }

    func observed(_ result: TurnEngineResult, reason: TurnEngineResult.TerminalReason) -> TurnEngineResult {
        result.observingTerminal(reason: reason, counters: tally.counters, cognitiveContextDelivered: owed.cognitiveContextDelivered)
    }

    func stopCarryingPartial() -> Error {
        TurnEngineError.streamCancelled(
            partial: toolCallCodec.visiblePrefix(in: voice.visibleText),
            underlying: CancellationError())
    }
}
