import Dispatch
import Foundation
import MindCore
import NativeAgentCore
import Synchronization
import PersistenceCore
import SenseCore
import ProviderRouting
import DeskCore
// Blueprint: | `TurnEngine+SessionHistory.swift` | Assemble checked transcript history held at the route's boundary before anything reads what it carries, bounded replay and its trace evidence |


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
    ) async throws -> (context: TurnContext, closedNs: UInt64)? {
        let rehearsing = work.rehearsingContext
        var trace = ContextStageTrace(turn: turn, partitioning: .historyBuild, startedNs: startedNs)
        trace.record(.historyEntry, since: startedNs, of: .historyBuild)
        let budgetStart = DispatchTime.now().uptimeNanoseconds
        let historyBudget: ContextBudgetPolicy.Resolved
        if rehearsing {
            if let window = turn.admission?.capabilities?.contextLength, window > 0 {
                historyBudget = try ContextBudgetPolicy.resolve(windowTokens: window)
            } else {
                historyBudget = ContextBudgetPolicy.floorBudget(floors: ContextBudgetPolicy.floors, windowTokens: nil)
            }
        } else {
            historyBudget = try ContextBudgetPolicy.resolve(turn: turn)
        }
        trace.record(.historyBudget, since: budgetStart, of: .historyBuild)
        let queryMessage = queryUserMessage ?? userMessage
        let replacementAnswerID = turn.rows.replacementAssistantMessageID
        let currentTurnClock = clock()
        let quietHoursStart = DispatchTime.now().uptimeNanoseconds
        let quietHoursWindow = rehearsing ? nil : try readTurnQuietHours()
        let clockReading = Self.readTurnClock(now: currentTurnClock, quietHours: quietHoursWindow)
        trace.record(.historyQuietHours, since: quietHoursStart, of: .historyBuild)
        let strand = historyLimit > 0 ? try SessionStrand.user(sessionId, dataRoot: historyReader.dataRoot, turn: turn) : nil
        async let currentFacts = try currentTurnFacts(
            clock: clockReading,
            sessionID: sessionId,
            queryUserMessage: queryMessage, members: strand?.members.map(\.id).filter { $0 != Attention.stream } ?? [], turn: turn, work: work
        )
        let build = HistoryContextBuild(trace: trace)
        let (prior, priorStats, replacementQuestion, current, lineage) = try await readPromptHistory(build, sessionId: sessionId,
            surface: surface, historyLimit: historyLimit, historyReader: historyReader, excludeHistoryRunId: excludeHistoryRunId,
            replacementAnswerID: replacementAnswerID, strand: strand, turn: turn, rehearsing: rehearsing)
        let currentUser = await SessionHistoryPromptRenderer.renderables(current.map { [$0] } ?? [],
            dataRoot: historyReader.dataRoot, cacheableOnly: rehearsing).first
        let deliveryKey = current.flatMap { Self.deliveryKey(for: $0, sessionID: sessionId) }
        guard let (base, preparedHistory, replay) = try await buildHistoryBase(build, prior: prior, dataRoot: historyReader.dataRoot,
            surface: surface, userMessage: userMessage, sessionId: sessionId, personaOverride: personaOverride, imageBlocks: imageBlocks,
            queryMessage: queryMessage, deliveryKey: deliveryKey, clockReading: clockReading, historyLimit: historyLimit,
            historyBudget: historyBudget, replacementQuestion: replacementQuestion,
            currentUser: currentUser, lineage: lineage, turn: turn, work: work) else {
            _ = try await currentFacts
            return nil
        }
        let contextWithHistory = historyThreadedContext(build, base: base, prior: prior, priorStats: priorStats,
            preparedHistory: preparedHistory, replay: replay, historyBudget: historyBudget)
        trace = build.trace
        let runtimeStartNs = DispatchTime.now().uptimeNanoseconds
        let facts = try await currentFacts
        let joinedNs = DispatchTime.now().uptimeNanoseconds
        trace.record(.factsJoin, since: runtimeStartNs, until: joinedNs, of: .historyBuild)
        let clocked = try await contextByAppendingCurrentTurnFacts(
            contextWithHistory, facts: facts, sessionID: sessionId, clockNowOverride: currentTurnClock, trace: &trace, turn: turn, work: work)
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

    private func readPromptHistory(
        _ build: HistoryContextBuild, sessionId: String, surface: String, historyLimit: Int,
        historyReader: SessionHistoryReader, excludeHistoryRunId: String?,
        replacementAnswerID: String?, strand: SessionStrand?, turn: Turn, rehearsing: Bool
    ) async throws -> (prior: [HistoryChatMessage], priorStats: SessionHistoryReadStats, replacementQuestion: String?,
                       current: HistoryChatMessage?, lineage: SessionStrand.Lineage?) {
        var trace = build.trace
        let replacementQuestion = Mutex(turn.rows.replacementUserMessageID)
        @Sendable func beforeReplacedQuestion(_ messages: [HistoryChatMessage]) throws -> [HistoryChatMessage] {
            if let id = turn.resumingCheckpoint?.replacementUserMessageID {
                try SessionHistoryTail.requireQuestion(id, in: messages)
            }
            let id = replacementQuestion.withLock { questionID in
                if questionID == nil,
                   let answer = replacementAnswerID,
                   let end = messages.firstIndex(where: { $0.extras?.objectValue?["id"] == .string(answer) }),
                   let question = messages[..<end].last(where: { $0.role == "user" }),
                   let savedID = question.extras?.objectValue?["id"]?.stringValue {
                    questionID = savedID
                }
                return questionID
            }
            return SessionHistoryTail.select(messages, beforeQuestionID: id, excludingRunID: excludeHistoryRunId)
        }
        var prior: [HistoryChatMessage]
        let priorStats: SessionHistoryReadStats
        var current: HistoryChatMessage?
        var lineage: SessionStrand.Lineage?
        if sessionId == Attention.stream {
            prior = []
            priorStats = SessionHistoryReadStats(mode: "mind_stream")
        } else if historyLimit > 0 {
            let selected: SessionHistoryReadResult
            var read: [String] = []
            let promptReadStart = DispatchTime.now().uptimeNanoseconds
            do {
                let own = try await readTranscript(sessionId, historyReader: historyReader, trace: &trace)
                selected = own.result
                let messages = own.messages
                prior = try beforeReplacedQuestion(messages)
                let question = replacementQuestion.withLock { $0 }
                if let run = excludeHistoryRunId ?? question {
                    current = messages.last { row in
                        row.extras?.objectValue.map { SentTurnContext.matches($0, runID: run, userMessageID: question) } ?? false
                    }
                }
                if let strand {
                    var horizon = clock()
                    if let question, !strand.members.isEmpty {
                        guard let asked = messages.first(where: { $0.savedMessageID == question })
                            .flatMap({ NativeTimestampFormat.parseISO8601FractionalFirst($0.timestamp) }) else {
                            throw SessionStrand.Unreadable(conversation: sessionId, cause: SessionStrand.Unrecorded(
                                errorDescription: "The question being answered again has no readable recorded time."))
                        }
                        horizon = min(horizon, asked)
                    }
                    var weave = strand.weave(own: prior, current: excludeHistoryRunId, before: horizon)
                    for member in strand.members {
                        guard weave.reaches(member) else { break }
                        let other = try await readTranscript(member.id, historyReader: historyReader, trace: &trace)
                        if other.result.stats.mode == "missing" {
                            guard !member.holdsMessages else {
                                throw SessionStrand.Unreadable(conversation: member.id, cause: SessionStrand.Unrecorded(
                                    errorDescription: "The conversation list records messages for it, but its transcript is missing."))
                            }
                            continue
                        }
                        read.append(member.id)
                        var thoughts: Set<String> = []
                        if member.id == Attention.stream {
                            let source = "experiences/experiences.sqlite"
                            do {
                                thoughts = try await ExperienceStore.at(historyReader.dataRoot)
                                    .unsteeredThoughts(SessionStrand.thoughts(in: other.messages))
                                if !rehearsing {
                                    RepairOwed.settle(historyReader.dataRoot, operation: "context.thoughts:" + sessionId,
                                        evidence: .init(source: source, id: turn.id))
                                }
                            } catch {
                                if rehearsing || error is CancellationError { throw error }
                                RepairOwed.owe(historyReader.dataRoot, id: UUID().uuidString, kind: .run,
                                    operation: "context.thoughts:" + sessionId, owner: source,
                                    words: "My reading of which thoughts no one steered is unavailable, so none joined this turn's "
                                        + "history: \(error.localizedDescription). Repair \(source).")
                            }
                        }
                        try weave.take(other.messages, from: member, unsteered: thoughts)
                    }
                    let woven = weave.woven
                    prior = woven.rows
                    lineage = woven.lineage
                }
                trace.record(.promptRead, since: promptReadStart, of: .historyBuild)
            } catch {
                trace.record(.promptRead, since: promptReadStart)
                let unreadable = error as? SessionStrand.Unreadable
                let cause = unreadable?.cause ?? error
                if rehearsing || cause is CancellationError { throw cause }
                let failed = unreadable?.conversation ?? sessionId
                let path = historyReader.dataRoot.appendingPathComponent("chat/messages/\(failed).jsonl").path
                let nextCall = ToolFailureError.call("app", ["action": .string("files.read"), "args": .object(["path": .string(path)])])
                let whose = failed == sessionId ? "This conversation's history" : "The history of the user's conversation \(failed)"
                let failure = ToolFailureError(
                    "\(whose) could not be read: \(cause.localizedDescription) Repair its retained transcript before continuing.",
                    effects: .none, owner: path, nextCall: nextCall, code: "transcript_unavailable", recovery: .repair)
                RepairOwed.owe(historyReader.dataRoot, id: UUID().uuidString, kind: .run,
                    operation: "chat.history:\(failed)", owner: path, words: failure.localizedDescription, nextCall: nextCall)
                TurnTraceBus.fireFromContext(kind: "context.history.failed", sessionId: sessionId, surface: surface,
                    payload: .object(["code": .string("transcript_unavailable"), "reason": .string(cause.localizedDescription),
                                      "conversation": .string(failed)]), turn: turn)
                throw failure
            }
            if !rehearsing {
                for id in (selected.stats.mode != "missing" ? [sessionId] : []) + read {
                    RepairOwed.settle(historyReader.dataRoot, operation: "chat.history:\(id)", evidence: .init(source: "transcript", id: id))
                }
            }
            if let birth = turn.lineBirth, birth.line == sessionId {
                prior = try await bornKnowing(birth.from, historyReader: historyReader, surface: surface, turn: turn, rehearsing: rehearsing) + prior
            }
            priorStats = selected.stats
        } else {
            prior = []
            priorStats = SessionHistoryReadStats(mode: "history_disabled")
        }
        build.trace = trace
        return (prior, priorStats, replacementQuestion.withLock { $0 }, current, lineage)
    }

    private func readTranscript(_ id: String, historyReader: SessionHistoryReader, trace: inout ContextStageTrace) async throws
        -> (result: SessionHistoryReadResult, messages: [HistoryChatMessage]) {
        do {
            let readStart = DispatchTime.now().uptimeNanoseconds
            let read = try await historyReader.transcriptBytes(forSessionId: id)
            let readNs = DispatchTime.now().uptimeNanoseconds &- readStart
            trace.record(.promptReadFile, nanoseconds: read.fileNanoseconds, of: .promptRead)
            trace.record(.promptReadReaderHop, nanoseconds: readNs &- read.fileNanoseconds, of: .promptRead)
            let selected = historyReader.promptMessagesWithStats(transcript: read.bytes)
            let replay = selected.stats
            trace.record(.promptReadLines, nanoseconds: replay.splitNanoseconds, of: .promptRead)
            trace.record(.promptReadRowMemo, nanoseconds: replay.rowMemoNanoseconds, of: .promptRead)
            trace.record(.promptReadSelect, nanoseconds: replay.selectNanoseconds, of: .promptRead)
            trace.record(.promptReadMemoWrite, nanoseconds: replay.memoWriteNanoseconds, of: .promptRead)
            return (selected, try selected.checkedMessages())
        } catch {
            if error is CancellationError { throw error }
            throw SessionStrand.Unreadable(conversation: id, cause: error)
        }
    }

    private func bornKnowing(_ birth: AgentJob.Birth, historyReader: SessionHistoryReader, surface: String, turn: Turn,
                             rehearsing: Bool) async throws -> [HistoryChatMessage] {
        do {
            let read = try await historyReader.transcriptBytes(forSessionId: birth.session)
            return try historyReader.promptMessages(transcript: read.bytes, through: birth.boundary, withholding: birth.withheld)
        } catch {
            if rehearsing || error is CancellationError { throw error }
            let path = historyReader.dataRoot.appendingPathComponent("chat/messages/\(birth.session).jsonl").path
            let nextCall = ToolFailureError.call("app", ["action": .string("files.read"), "args": .object(["path": .string(path)])])
            let failure = ToolFailureError("""
                The conversation \(birth.session) this line was born knowing could not be read: \(error.localizedDescription) Repair that \
                conversation's retained transcript before continuing.
                """, effects: .none, owner: path, nextCall: nextCall, code: "transcript_unavailable", recovery: .repair)
            RepairOwed.owe(historyReader.dataRoot, id: UUID().uuidString, kind: .run,
                operation: "chat.history:\(birth.session)", owner: path, words: failure.localizedDescription, nextCall: nextCall)
            TurnTraceBus.fireFromContext(kind: "context.history.failed", sessionId: birth.session, surface: surface,
                payload: .object(["code": .string("transcript_unavailable"), "reason": .string(error.localizedDescription)]), turn: turn)
            throw failure
        }
    }

    private static func deliveryKey(for row: HistoryChatMessage, sessionID: String) -> String? {
        guard let id = row.savedMessageID else { return nil }
        let savedSession = row.extras?.objectValue?["sessionId"]?.stringValue ?? sessionID
        return ContextStableID.delivery(sessionID: savedSession, userMessageID: id)
    }

    private func buildHistoryBase(
        _ build: HistoryContextBuild, prior: [HistoryChatMessage], dataRoot: URL, surface: String, userMessage: String, sessionId: String,
        personaOverride: String?, imageBlocks: [LLMContentBlock], queryMessage: String, deliveryKey: String?,
        clockReading: TurnClockReading, historyLimit: Int, historyBudget: ContextBudgetPolicy.Resolved,
        replacementQuestion: String?, currentUser: SessionHistoryPromptRenderer.Renderable?, lineage: SessionStrand.Lineage?,
        turn: Turn, work: ChatTurnWork
    ) async throws -> (base: TurnContext, preparedHistory: [SessionHistoryPromptRenderer.Renderable], replay: HistoryReplay)? {
        var trace = build.trace
        let preparedHistory = await trace.measure(.prepare, of: .historyBuild) {
            await SessionHistoryPromptRenderer.renderables(prior, dataRoot: dataRoot, cacheableOnly: work.rehearsingContext)
        }
        try Task.checkCancellation()
        let replay: HistoryReplay? = work.rehearsingContext ? nil : historyReplay(prior: prior, preparedHistory: preparedHistory,
            historyLimit: historyLimit, historyBudget: historyBudget, queryMessage: queryMessage,
            replacementQuestion: replacementQuestion, currentUser: currentUser, lineage: lineage, sessionId: sessionId,
            dataRoot: dataRoot, trace: &trace, turn: turn, work: work)
        let exchangesStart = DispatchTime.now().uptimeNanoseconds
        let paired = ConversationHistory.pairExchanges(prior.map { row in
            let fields = row.extras?.objectValue
            let question = row.role == "assistant" ? fields?["metadata"]?.objectValue?["questionRunId"]?.stringValue : nil
            return (fields?["sessionId"]?.stringValue ?? sessionId, question ?? fields?["runId"]?.stringValue, row.role,
                    row.role == "user" || row.role == "assistant")
        })
        func relevanceWords(_ row: HistoryChatMessage) -> String {
            if row.role == "assistant" { return ToolCallParser.stripProtocolDebris(row.content) }
            let origin = row.extras?.objectValue?["metadata"]?.objectValue?["origin"]?.objectValue
            guard row.role == "user", origin?["surface"] == .string("agent-bridge"), origin?["authored"] == .string("agent"),
                  row.content.hasPrefix(PeerTurnEffectPolicy.turnHeaderOpening) else { return row.content }
            return PeerTurnEffectPolicy.contactMessage(in: row.content) ?? row.content
        }
        let recentExchangeStarts = paired.indices.reversed().lazy.filter { index in
            paired[index].row == paired[index].exchange
        }.prefix(ContextSelectionConfiguration().memoryRestTurns).reversed()
        let exchangePositions = Dictionary(uniqueKeysWithValues: recentExchangeStarts.enumerated().map {
            (paired[$0.element].exchange, $0.offset)
        })
        var recentDeliveryKeys = Array(repeating: [String](), count: exchangePositions.count)
        for entry in paired[(recentExchangeStarts.first ?? paired.endIndex)...] {
            let row = prior[entry.row]
            guard let index = exchangePositions[entry.exchange], row.role == "user" else { continue }
            if let key = Self.deliveryKey(for: row, sessionID: sessionId) {
                recentDeliveryKeys[index].append(key)
            }
            recentDeliveryKeys[index].append(ContextStableID.delivery(text: relevanceWords(row)))
        }
        let exchange = SessionHistoryPromptRenderer.lastExchangeIndices(prior, sessionID: sessionId,
            conversation: { $0.extras?.objectValue?["sessionId"]?.stringValue },
            isUsers: { SessionHistoryPromptRenderer.shape($0).role == "user" && !SessionHistoryPromptRenderer.opensOwnThought($0) },
            isAgent: { $0.role == "assistant" && !relevanceWords($0).allSatisfy(\.isWhitespace) })
        let recentTurns = [exchange?.asked, exchange?.answered].compactMap { $0.map { relevanceWords(prior[$0]) } }
        let offeredToolNames = ToolDispatcher.alwaysOnCoreNames
        var opening = turn
        opening[LifeDeliveredHere.self] = Self.lifeDelivered(in: prior, sessionID: sessionId)
        opening[SessionStrand.Taken.self] = replay?.spec.strand?.units ?? []
        let baseStartNs = DispatchTime.now().uptimeNanoseconds
        trace.record(.historyExchanges, since: exchangesStart, until: baseStartNs, of: .historyBuild)
        let rawBase: TurnContext
        do {
            guard let built = try await buildTurnContext(
                surface: surface,
                userMessage: userMessage,
                personaOverride: personaOverride,
                imageBlocks: imageBlocks,
                recallQueryOverride: nil,
                includeClockContext: false,
                sessionID: sessionId,
                recentTurns: recentTurns,
                deliveryKey: deliveryKey,
                recentDeliveryKeys: recentDeliveryKeys,
                queryUserMessage: queryMessage,
                clockReading: clockReading,
                offeredToolNames: offeredToolNames,
                recallHistory: preparedHistory,
                budget: historyBudget,
                startedNs: baseStartNs,
             turn: opening, work: work) else { return nil }
            let returnedNs = DispatchTime.now().uptimeNanoseconds
            rawBase = built.context
            trace.record(.contextBase, since: baseStartNs, until: built.closedNs, of: .historyBuild)
            trace.record(.contextBaseReturn, since: built.closedNs, until: returnedNs, of: .historyBuild)
        } catch {
            trace.record(.contextBase, since: baseStartNs)
            throw error
        }
        let base = rawBase
        build.trace = trace
        guard let replay else { return nil }
        return (base, preparedHistory, replay)
    }

    typealias HistoryReplay = (spec: SessionReplaySpec, projected: SessionHistoryMessages.Result)

    private func historyReplay(
        prior: [HistoryChatMessage], preparedHistory: [SessionHistoryPromptRenderer.Renderable], historyLimit: Int,
        historyBudget: ContextBudgetPolicy.Resolved, queryMessage: String, replacementQuestion: String?,
        currentUser: SessionHistoryPromptRenderer.Renderable?, lineage: SessionStrand.Lineage?, sessionId: String, dataRoot: URL,
        trace: inout ContextStageTrace, turn: Turn, work: ChatTurnWork
    ) -> HistoryReplay {
        let admissionStart = DispatchTime.now().uptimeNanoseconds
        defer { trace.record(.historyAdmission, since: admissionStart, of: .historyBuild) }
        var spec = SessionReplaySpec(replacementUserMessageID: replacementQuestion)
        spec.strand = lineage
        spec.currentUser = currentUser
        spec.historyReceipts = { heldIdentities in
            ChatTranscriptEvidenceRendering.recentReceiptStrip(from: prior, excluding: heldIdentities)
        }
        spec.historyLeads = SessionReplaySpec.EarlierLeads { heldIdentities in
            SessionHistoryPromptRenderer.renderDetailed(
                renderables: preparedHistory,
                deliveredHistoryIdentities: heldIdentities,
                userMessage: queryMessage,
                sessionID: sessionId,
                historyLimit: historyLimit,
                budget: historyBudget
            )
        }
        guard let admission = SessionHistoryMessages.admission(renderables: preparedHistory, historyLimit: historyLimit) else {
            return (spec.carrying([], retaining: []), .empty)
        }
        let tail = SessionHistoryTail(admission)
        spec.historySnapshot = tail
        var from = 0
        if work.fit != nil, !(work.prefixTelemetry?.marksRequestShapeUnmeasured == true), let admitted = turn.admission {
            let boundary = Result {
                try SessionRequestFit.heldRow(spec, tail, sessionId: sessionId, model: admitted.model, provider: admitted.provider,
                                              dataRoot: dataRoot)
            }
            spec.heldBoundary = boundary
            if case .success(let held?) = boundary { from = held }
        }
        let projected = tail.project(from: from)
        return (spec.carrying(projected.historyIdentities, retaining: tail.runs(from: from)), projected)
    }

    private func historyThreadedContext(
        _ build: HistoryContextBuild, base: TurnContext, prior: [HistoryChatMessage], priorStats: SessionHistoryReadStats,
        preparedHistory: [SessionHistoryPromptRenderer.Renderable], replay: HistoryReplay, historyBudget: ContextBudgetPolicy.Resolved
    ) -> TurnContext {
        var trace = build.trace
        let projected = replay.projected
        let historyMessageChars = projected.messages.reduce(0) { total, message in
            total + message.content.reduce(0) {
                if case .text(let text) = $1 { return $0 + text.count }
                return $0
            }
        }
        trace.setLabel("prefix.shapeVersion", "v2Prefix")
        trace.setCount("prefix.historyMessageCount", projected.messages.count)
        trace.setCount("prefix.historyMessageChars", historyMessageChars)
        trace.setCount("prefix.replayedTurnCount", projected.replayedRunIds.count)
        trace.setCount("history.heldRows", projected.historyIdentities.count)
        trace.setCount("history.reachedRows", preparedHistory.count - projected.historyIdentities.count)
        trace.setCount("budget.windowTokens", historyBudget.windowTokens ?? 0)
        trace.setFlag("budget.derived", historyBudget.isDerived)
        trace.setCount("budget.memoryBlockChars", historyBudget.memoryBlockChars)
        trace.setCount("budget.recallRowLimit", historyBudget.recallRowLimit)
        let worldStart = DispatchTime.now().uptimeNanoseconds
        let historyBlock = SessionHistoryPromptRenderer.worldRecord(from: prior)
        trace.record(.historyWorld, since: worldStart, of: .historyBuild)
        trace.setCount("history.prompt.sourceBytes", priorStats.sourceBytes)
        trace.setCount("history.prompt.bytesRead", priorStats.bytesRead)
        trace.setCount("history.prompt.linesRead", priorStats.linesRead)
        trace.setCount("history.prompt.decoded", priorStats.decodedCount)
        trace.setCount("history.prompt.decodeCacheHits", priorStats.decodeCacheHits)
        trace.setCount("history.prompt.decodeCacheMisses", priorStats.decodeCacheMisses)
        trace.setCount("history.prompt.memoKeyWrites", priorStats.memoKeyWrites)
        trace.setCount("history.prompt.excludedByRunId", priorStats.excludedByRunId)
        trace.setCount("history.prompt.returned", priorStats.returnedCount)
        trace.setFlag("history.prompt.truncated", priorStats.truncated)
        trace.setCount("history.priorCount", prior.count)
        trace.setCount("history.strandConversations", replay.spec.strand?.conversations.count ?? (prior.isEmpty ? 0 : 1))
        trace.setCount("historyBlockChars", historyBlock?.count ?? 0)
        var contextWithHistory = base
        if let historyBlock {
            contextWithHistory.turnReach.history = historyBlock
        }
        contextWithHistory.historyMessages = projected.messages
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
        let historyMessageChars = context.historyMessages.reduce(0) { total, message in
            total + message.content.reduce(0) { if case .text(let text) = $1 { $0 + text.count } else { $0 } }
        }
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
