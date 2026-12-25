import Dispatch
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import ProviderRouting
import DeskCore
// Blueprint: | `TurnEngine+SessionHistory.swift` | Bring the conversation and the life around it up to now, none of it for a turn that looks fresh, beside the other reads a turn opens with (`openHistory`), then lay this turn over them: the route's boundary, the question and what may be shown, before anything reads what the replay carries, and its trace evidence |


extension TurnEngine {
    public func buildTurnContextWithHistory(
        surface: String,
        userMessage: String,
        sessionId: String,
        historyLimit: Int,
        historyReader: SessionHistoryReader,
        personaOverride: String?,
        excludeHistoryRunId: String? = nil,
        imageBlocks: [LLMContentBlock] = [],
        queryUserMessage: String? = nil,
        startedNs: UInt64,
        turn: Turn, work: ChatTurnWork
    ) async throws -> (context: TurnContext, closedNs: UInt64) {
        let historyLimit = turn.looksFresh ? 0 : historyLimit
        var trace = ContextStageTrace(turn: turn, partitioning: .historyBuild, startedNs: startedNs)
        trace.record(.historyEntry, since: startedNs, of: .historyBuild)
        let budgetStart = DispatchTime.now().uptimeNanoseconds
        let historyBudget = try ContextBudgetPolicy.resolve(turn: turn)
        trace.record(.historyBudget, since: budgetStart, of: .historyBuild)
        let queryMessage = queryUserMessage ?? userMessage
        let currentTurnClock = clock()
        let quietHoursStart = DispatchTime.now().uptimeNanoseconds
        let quietHoursWindow = try readTurnQuietHours()
        let clockReading = Self.readTurnClock(now: currentTurnClock, quietHours: quietHoursWindow)
        trace.record(.historyQuietHours, since: quietHoursStart, of: .historyBuild)
        async let currentFacts = try currentTurnFacts(
            clock: clockReading,
            sessionID: sessionId,
            queryUserMessage: queryMessage, turn: turn, work: work
        )
        let build = HistoryContextBuild(trace: trace)
        let (base, prompt) = try await buildHistoryBase(build, surface: surface, userMessage: userMessage, sessionId: sessionId,
            history: HistoryRequest(session: sessionId, surface: surface, limit: historyLimit, reader: historyReader, excludedRun: excludeHistoryRunId),
            personaOverride: personaOverride, imageBlocks: imageBlocks, queryMessage: queryMessage,
            clockReading: clockReading, historyBudget: historyBudget, turn: turn, work: work)
        let read = prompt.read, laid = prompt.laid
        try Task.checkCancellation()
        let replay = historyReplay(build, laid: laid, historyLimit: historyLimit, historyBudget: historyBudget, queryMessage: queryMessage,
            replacementQuestion: read.question, currentUser: prompt.currentUser, told: prompt.told, lineage: read.lineage, sessionId: sessionId,
            dataRoot: historyReader.dataRoot, turn: turn, work: work)
        let contextWithHistory = historyThreadedContext(build, base: base, laid: laid, world: prompt.world, stats: read.stats,
            replay: replay, historyBudget: historyBudget)
        trace = build.trace
        let runtimeStartNs = DispatchTime.now().uptimeNanoseconds
        let facts = try await currentFacts
        let joinedNs = DispatchTime.now().uptimeNanoseconds
        trace.record(.factsJoin, since: runtimeStartNs, until: joinedNs, of: .historyBuild)
        let clocked = try await contextByAppendingCurrentTurnFacts(
            contextWithHistory, facts: facts, history: prompt.room.rows, sessionID: sessionId, trace: &trace, turn: turn, work: work)
        var finalContext = clocked
        let composedNs = DispatchTime.now().uptimeNanoseconds
        trace.record(.factsCompose, since: joinedNs, until: composedNs, of: .historyBuild)
        trace.record(ContextStageName.contextClockRuntime, since: runtimeStartNs, until: composedNs)
        trace.setCount("userMessageChars", finalContext.userMessage.count)
        trace.setCount("toolSchemaCount", finalContext.toolSchemas.count)
        let closedNs = DispatchTime.now().uptimeNanoseconds
        finalContext.preparationMs = trace.emit(kind: "context.history.summary", surface: surface, closedAt: closedNs)
        return (finalContext, closedNs)
    }

    struct HistoryRequest: Sendable {
        let session: String
        let surface: String
        let limit: Int
        let reader: SessionHistoryReader
        let excludedRun: String?
    }

    struct PromptHistory: Sendable {
        var rows: [HistoryChatMessage] = []
        var room: [HistoryChatMessage]?
        var lastCalls: [HistoryChatMessage] = []
        var unread: [String] = []
        var stats: SessionHistoryReadStats
        var question: String?
        var current: HistoryChatMessage?
        var lineage: SessionStrand.Lineage?
        var tallies: [StandingTranscripts.Tally] = []
    }

    struct LaidPrompt: Sendable {
        let read: PromptHistory
        let laid: LaidHistory
        let room: LaidHistory
        var currentUser: SessionHistoryPromptRenderer.Renderable?
        var told: String?
        var world: String?
        var recentTurns: [String] = []
    }

    @concurrent nonisolated func openHistory(_ request: HistoryRequest?, turn: Turn) async throws -> (prompt: LaidPrompt, trace: ContextStageTrace) {
        let build = HistoryContextBuild(trace: ContextStageTrace(turn: turn))
        guard let request else {
            let none = LaidHistory(names: [:])
            return (LaidPrompt(read: PromptHistory(stats: SessionHistoryReadStats(mode: "history_disabled")), laid: none, room: none), build.trace)
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let strand = request.limit > 0 ? try SessionStrand.view(from: request.session, dataRoot: request.reader.dataRoot, turn: turn) : nil
        build.trace.record(.historyStrand, since: start, of: .historyOpening)
        let prompt = try await layPromptHistory(build, request, strand: strand, turn: turn)
        build.trace.record(.historyOpening, since: start)
        return (prompt, build.trace)
    }

    private nonisolated func layPromptHistory(
        _ build: HistoryContextBuild, _ request: HistoryRequest, strand: SessionStrand?, turn: Turn
    ) async throws -> LaidPrompt {
        let sessionId = request.session, historyReader = request.reader
        let read = try await readPromptHistory(build, request, strand: strand, turn: turn)
        let layingStart = DispatchTime.now().uptimeNanoseconds
        let laid = try await LaidHistories.now(read.rows, in: sessionId, dataRoot: historyReader.dataRoot)
        let currentUser = try read.current.flatMap { try SessionHistoryPromptRenderer.renderable($0, dataRoot: historyReader.dataRoot) }
        let room = try read.room.map { try LaidHistory($0, names: laid.names) } ?? laid
        let told: [String] = try [ChatTranscriptEvidenceRendering.lastTurnWhole(read.lastCalls)].compactMap { $0 } + read.unread
        build.trace.record(.prepare, since: layingStart, of: .historyOpening)
        let worldStart = DispatchTime.now().uptimeNanoseconds
        let world = try SessionHistoryPromptRenderer.worldRecord(from: room.rows)
        let exchangesStart = DispatchTime.now().uptimeNanoseconds
        build.trace.record(.historyWorld, since: worldStart, until: exchangesStart, of: .historyOpening)
        let recentTurns = Self.lastExchange(room.rows, in: sessionId)
        build.trace.record(.historyExchanges, since: exchangesStart, of: .historyOpening)
        if let own = read.tallies.first {
            build.trace.setCount("history.prompt.bytesRead", own.read.bytes)
            build.trace.setCount("history.rowsBrought", read.tallies.reduce(0) { $0 + $1.read.rows })
            build.trace.setCount("history.rowsStanding", read.tallies.reduce(0) { $0 + $1.stood })
        }
        return LaidPrompt(read: read, laid: laid, room: room, currentUser: currentUser,
                          told: told.joined(separator: "\n\n"), world: world, recentTurns: recentTurns)
    }

    private nonisolated func readPromptHistory(
        _ build: HistoryContextBuild, _ request: HistoryRequest, strand: SessionStrand?, turn: Turn
    ) async throws -> PromptHistory {
        let sessionId = request.session, surface = request.surface, historyReader = request.reader, excludeHistoryRunId = request.excludedRun
        let replacementAnswerID = turn.rows.replacementAssistantMessageID
        var history = PromptHistory(stats: SessionHistoryReadStats(mode: sessionId == Attention.stream ? "mind_stream" : "history_disabled"),
                                    question: turn.rows.replacementUserMessageID)
        guard request.limit > 0 else { return history }
        let mind = sessionId == Attention.stream
        var born: [HistoryChatMessage] = [], unread: [SessionStrand.Unreadable] = []
        if let birth = turn.lineBirth, birth.line == sessionId {
            let knowing = try await bornKnowing(birth.from, historyReader: historyReader, surface: surface, turn: turn)
            born = knowing.messages
            if let missing = knowing.missing { unread.append(.init(conversation: birth.from.session, cause: missing)) }
        }
        let promptReadStart = DispatchTime.now().uptimeNanoseconds
        do {
            var saved = born, cut: Date?, opening: ChatSession.WorkOpening?
            if !mind {
                let own = try await SessionStrand.transcript(sessionId, reader: historyReader)
                build.trace.record(.promptReadOwn, since: promptReadStart, of: .promptRead)
                let selected = own.value?.replay ?? SessionHistoryReadResult(messages: [], stats: SessionHistoryReadStats(mode: "missing"))
                let messages = selected.messages
                history.stats = selected.stats
                if let missing = selected.missing { unread.append(.init(conversation: sessionId, cause: missing)) }
                history.tallies = [own.tally]
                if WorkConversation.handle(sessionId) != nil {
                    let read = try await WorkConversation.opening(in: sessionId, saved: own.value, allowed: strand != nil, dataRoot: historyReader.dataRoot)
                    opening = read.link
                    if let issue = read.issue { history.unread.append(issue) }
                }
                if let id = turn.resumingCheckpoint?.replacementUserMessageID {
                    try SessionHistoryTail.requireQuestion(id, in: messages)
                }
                if history.question == nil, let replacementAnswerID {
                    history.question = SessionHistoryTail.question(before: replacementAnswerID, in: messages)?.savedMessageID
                }
                let question = history.question
                saved += SessionHistoryTail.select(messages, beforeQuestionID: question, excludingRunID: excludeHistoryRunId)
                if let run = excludeHistoryRunId ?? question {
                    history.current = messages.last { SentTurnContext.matches($0, runID: run, userMessageID: question) }
                }
                if let question, strand != nil {
                    guard let asked = messages.firstIndex(where: { $0.savedMessageID == question }) else {
                        throw SessionStrand.Unreadable(conversation: sessionId, cause: SessionStrand.Unrecorded(
                            errorDescription: "It no longer holds the question being answered again."))
                    }
                    cut = SettledMoment.dates(of: messages)[asked]
                }
            }
            if let strand {
                let causes = try await mind ? self.causes(of: turn, historyReader: historyReader) : (turns: [], unread: nil)
                let woven = try await strand.woven(own: saved, opening: causes.turns, work: opening, current: excludeHistoryRunId, before: cut, reader: historyReader)
                history.rows = woven.rows
                history.lastCalls = mind ? [] : woven.lastCalls
                history.lineage = woven.lineage
                if !strand.atUsersDoor { history.room = woven.room }
                unread += woven.unread
                if let issue = causes.unread { history.unread.append(issue) }
                if let opening, !woven.hasOpening, !unread.contains(where: { $0.conversation == opening.session }) {
                    history.unread.append("I can’t open the original exchange in the conversations available here.")
                }
                history.tallies += woven.tallies
                build.trace.take(woven.trace)
            } else {
                let room = try SettledMoment.room(saved)
                history.rows = room.rows
                history.lastCalls = room.lastCalls
            }
            history.unread += unread.map { missing in
                Self.unreadableHistory(missing.conversation, cause: missing.cause, words: """
                    My conversation \(missing.conversation) does not read whole, so what does not read there is missing from my life here: \
                    \(missing.cause.localizedDescription) Repair its retained transcript.
                    """, dataRoot: historyReader.dataRoot, sessionId: sessionId, surface: surface, turn: turn).localizedDescription
            }
            build.trace.record(.promptRead, since: promptReadStart, of: .historyOpening)
        } catch {
            build.trace.record(.promptRead, since: promptReadStart)
            let unreadable = error as? SessionStrand.Unreadable
            let cause = unreadable?.cause ?? error
            if cause is CancellationError { throw cause }
            let failed = unreadable?.conversation ?? sessionId
            let whose = failed == sessionId ? "This conversation's history" : "The history of the user's conversation \(failed)"
            throw Self.unreadableHistory(failed, cause: cause, words: """
                \(whose) could not be read: \(cause.localizedDescription) Repair its retained transcript before continuing.
                """, dataRoot: historyReader.dataRoot, sessionId: sessionId, surface: surface, turn: turn)
        }
        return history
    }

    private nonisolated func causes(of turn: Turn, historyReader: SessionHistoryReader) async throws -> (turns: [ExperienceStore.CausingTurn], unread: String?) {
        let store = ExperienceStore.at(historyReader.dataRoot)
        await store.drained()
        do { return (try await store.turns(behind: turn.envelope?.answerExperienceID ?? turn.id), nil) }
        catch {
            if error is CancellationError { throw error }
            return ([], "What led to this could not be read: " + error.localizedDescription)
        }
    }

    private nonisolated func bornKnowing(_ birth: AgentJob.Birth, historyReader: SessionHistoryReader, surface: String, turn: Turn) async throws -> SessionHistoryReadResult {
        do {
            return try StandingTranscript.messages(in: await historyReader.standing(birth.session).value,
                                                   through: birth.boundary, withholding: birth.withheld)
        } catch {
            if error is CancellationError { throw error }
            throw Self.unreadableHistory(birth.session, cause: error, words: """
                The conversation \(birth.session) this line was born knowing could not be read: \(error.localizedDescription) Repair that \
                conversation's retained transcript before continuing.
                """, dataRoot: historyReader.dataRoot, sessionId: birth.session, surface: surface, turn: turn)
        }
    }

    private static func unreadableHistory(_ conversation: String, cause: any Error, words: String, dataRoot: URL, sessionId: String,
                                          surface: String, turn: Turn) -> ToolFailureError {
        let path = dataRoot.appendingPathComponent("chat/messages/\(conversation).jsonl").path
        let nextCall = ToolFailureError.call("app", ["action": .string("files.read"), "args": .object(["path": .string(path)])])
        let failure = ToolFailureError(words, effects: .none, owner: path, nextCall: nextCall, code: "transcript_unavailable", recovery: .repair)
        TurnTraceBus.fireFromContext(kind: "context.history.failed", sessionId: sessionId, surface: surface,
            payload: .object(["code": .string("transcript_unavailable"), "reason": .string(cause.localizedDescription),
                              "conversation": .string(conversation)]), turn: turn)
        return failure
    }

    private func buildHistoryBase(
        _ build: HistoryContextBuild, surface: String, userMessage: String, sessionId: String, history: HistoryRequest,
        personaOverride: String?, imageBlocks: [LLMContentBlock], queryMessage: String,
        clockReading: TurnClockReading, historyBudget: ContextBudgetPolicy.Resolved,
        turn: Turn, work: ChatTurnWork
    ) async throws -> (context: TurnContext, prompt: LaidPrompt) {
        let baseStartNs = DispatchTime.now().uptimeNanoseconds
        do {
            let built = try await buildTurnContext(
                surface: surface,
                userMessage: userMessage,
                personaOverride: personaOverride,
                imageBlocks: imageBlocks,
                recallQueryOverride: nil,
                includeClockContext: false,
                sessionID: sessionId,
                history: history,
                queryUserMessage: queryMessage,
                clockReading: clockReading,
                offeredToolNames: ToolDispatcher.alwaysOnCoreNames,
                budget: historyBudget,
                startedNs: baseStartNs,
                turn: turn, work: work)
            let returnedNs = DispatchTime.now().uptimeNanoseconds
            build.trace.take(built.history.trace)
            build.trace.record(.contextBase, since: baseStartNs, until: built.closedNs, of: .historyBuild)
            build.trace.record(.contextBaseReturn, since: built.closedNs, until: returnedNs, of: .historyBuild)
            return (built.context, built.history.prompt)
        } catch {
            build.trace.record(.contextBase, since: baseStartNs)
            throw error
        }
    }

    private static func relevanceWords(_ row: HistoryChatMessage) -> String {
        if row.role == "assistant" { return ToolCallParser.stripProtocolDebris(row.content) }
        let origin = row.facts["origin"]?.objectValue
        guard row.role == "user", origin?["surface"] == .string("agent-bridge"), origin?["authored"] == .string("agent"),
              row.content.hasPrefix(PeerTurnEffectPolicy.turnHeaderOpening) else { return row.content }
        return PeerTurnEffectPolicy.contactMessage(in: row.content) ?? row.content
    }

    static func lastExchange(_ rows: [HistoryChatMessage], in session: String) -> [String] {
        let exchange = SessionHistoryPromptRenderer.lastExchangeIndices(rows, sessionID: session,
            conversation: { $0.session },
            isUsers: { SessionHistoryPromptRenderer.shape($0).role == "user" && !SessionHistoryPromptRenderer.opensOwnThought($0) },
            isAgent: { $0.role == "assistant" && !relevanceWords($0).allSatisfy(\.isWhitespace) })
        return [exchange?.asked, exchange?.answered].compactMap { $0.map { relevanceWords(rows[$0]) } }
    }

    typealias HistoryReplay = (spec: SessionReplaySpec, projected: SessionHistoryMessages.Result)

    private func historyReplay(
        _ build: HistoryContextBuild, laid: LaidHistory, historyLimit: Int,
        historyBudget: ContextBudgetPolicy.Resolved, queryMessage: String, replacementQuestion: String?,
        currentUser: SessionHistoryPromptRenderer.Renderable?, told: String?,
        lineage: SessionStrand.Lineage?, sessionId: String, dataRoot: URL,
        turn: Turn, work: ChatTurnWork
    ) -> HistoryReplay {
        let admissionStart = DispatchTime.now().uptimeNanoseconds
        defer { build.trace.record(.historyAdmission, since: admissionStart, of: .historyBuild) }
        var spec = SessionReplaySpec(replacementUserMessageID: replacementQuestion)
        spec.strand = lineage
        spec.currentUser = currentUser
        if currentUser == nil {
            let revision = turn.rows.draftRevision.flatMap { draft in turn.userText.map { draft.comparison(edit: $0) } }
            spec.hiddenHand = HeardTo.toldAbove(turn.rows.hiddenInput?.inHand ?? turn.rows.inHand, turn.rows.heardTo, revision: revision)
        }
        spec.told = told.flatMap { $0.isEmpty ? nil : $0 }
        spec.historyLeads = SessionReplaySpec.EarlierLeads { heldIdentities in
            SessionHistoryPromptRenderer.renderDetailed(
                laid,
                picture: try? ChatHistoryIndex.shared(dataRoot: dataRoot).picture(),
                deliveredHistoryIdentities: heldIdentities,
                userMessage: queryMessage,
                sessionID: sessionId,
                conversations: lineage?.names ?? [:],
                historyLimit: historyLimit,
                budget: historyBudget
            )
        }
        guard historyLimit > 0, !laid.rendered.isEmpty else { return (spec, .empty) }
        let tail = SessionHistoryTail(laid)
        spec.historySnapshot = tail
        var usage: LLMCallTraceRecorder.RouteUsage?
        if work.fit != nil, !(work.prefixTelemetry?.marksRequestShapeUnmeasured == true), let admitted = turn.admission {
            usage = try? SessionRequestFit.usage(spec, sessionId: sessionId, model: admitted.model, provider: admitted.provider,
                dataRoot: dataRoot)
        }
        let place = usage.flatMap { SessionRequestFit.heldPlace(spec, tail, usage: $0) }
        let from = place?.boundary ?? 0
        let projected = tail.project(from: from)
        if let place, let usage { SessionRequestFit.resumed(place, usage: usage, in: tail, replay: spec, window: projected.contextWindow) }
        return (spec, projected)
    }

    private func historyThreadedContext(
        _ build: HistoryContextBuild, base: TurnContext, laid: LaidHistory, world historyBlock: String?, stats: SessionHistoryReadStats,
        replay: HistoryReplay, historyBudget: ContextBudgetPolicy.Resolved
    ) -> TurnContext {
        var trace = build.trace
        let projected = replay.projected
        trace.setLabel("prefix.shapeVersion", "v2Prefix")
        trace.setCount("prefix.historyMessageCount", projected.messages.count)
        trace.setCount("prefix.historyMessageChars", projected.characters)
        trace.setCount("prefix.replayedTurnCount", projected.replayedRunIds.count)
        trace.setCount("history.heldRows", projected.historyIdentities.count)
        trace.setCount("history.reachedRows", laid.rendered.count - projected.historyIdentities.count)
        trace.setCount("budget.windowTokens", historyBudget.windowTokens ?? 0)
        trace.setFlag("budget.derived", historyBudget.isDerived)
        trace.setCount("budget.memoryBlockChars", historyBudget.memoryBlockChars)
        trace.setCount("budget.recallRowLimit", historyBudget.recallRowLimit)
        trace.setCount("history.prompt.sourceBytes", stats.sourceBytes)
        trace.setCount("history.prompt.linesRead", stats.linesRead)
        trace.setCount("history.prompt.decoded", stats.decodedCount)
        trace.setCount("history.prompt.excludedByRunId", stats.excludedByRunId)
        trace.setCount("history.prompt.returned", stats.returnedCount)
        trace.setFlag("history.prompt.truncated", stats.truncated)
        trace.setCount("history.priorCount", laid.rows.count)
        trace.setCount("history.strandConversations", replay.spec.strand?.conversations.count ?? (laid.rows.isEmpty ? 0 : 1))
        trace.setCount("historyBlockChars", historyBlock?.count ?? 0)
        var contextWithHistory = base
        if let historyBlock {
            contextWithHistory.turnReach.history = historyBlock
        }
        contextWithHistory.historyMessages = projected.messages
        contextWithHistory.historyCharacters = projected.characters
        contextWithHistory.historyIdentities = projected.historyIdentities
        contextWithHistory.historyReplaySpec = replay.spec
        contextWithHistory.historyContextWindow = projected.contextWindow
        build.trace = trace
        return contextWithHistory
    }

    final class HistoryContextBuild {
        var trace: ContextStageTrace
        init(trace: ContextStageTrace) { self.trace = trace }
    }

    nonisolated static func fireAssemblyStageEvent(surface: String, context: TurnContext, turn: Turn) {
        let segments = context.systemSegments
        let historyBlock = context.turnReach.history
        let historyMessageChars = context.heldCharacters
        let systemTotal = context.systemPrompt?.count ?? 0
        let stableChars = segments?.stable.count ?? 0
        let dynamicChars = segments?.dynamic.count ?? 0
        let historyChars = historyBlock.count
        let dynamicNonHistoryChars = max(0, dynamicChars - historyChars
            - (historyChars > 0 && dynamicChars > historyChars ? 2 : 0))
        let payload: [String: JSONValue] = [
            "stableChars": .int(Int64(stableChars)),
            "dynamicChars": .int(Int64(dynamicChars)),
            "dynamicNonHistoryChars": .int(Int64(dynamicNonHistoryChars)),
            "historyChars": .int(Int64(historyChars)),
            "currentChars": .int(Int64(context.userMessage.count)),
            "systemTotalChars": .int(Int64(systemTotal)),
            "recalledCount": .int(Int64(context.recalled.count)),
            "segmented": .bool(segments != nil),
            "segmentCount": .int(Int64(segments != nil ? 2 : 1)),
            "shapeVersion": .string("v2Prefix"),
            "historyMessageCount": .int(Int64(context.historyMessages.count)),
            "historyMessageChars": .int(Int64(historyMessageChars)),
        ]
        TurnTraceBus.fireFromContext(
            kind: "assembly.stage",
            surface: surface,
            payload: .object(payload),
            turn: turn
        )
    }
}
