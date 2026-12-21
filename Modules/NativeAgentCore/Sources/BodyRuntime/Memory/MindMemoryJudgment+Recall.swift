import Foundation
import NativeAgentCore
import MindCore
import NativeAgentShared
import ProviderRouting
import SenseCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment+Recall.swift` | Pack compact recall windows into one judgment, page longer evidence and cache checked relevance |

extension MindMemoryJudgment {
    struct RecallRoute: Sendable, Equatable {
        let snapshot: ProviderRoutingSnapshot
        let surface: String
        let admission: TurnRouteAdmission
        var model: String { admission.modelId }
        let payloadByteCap: Int
    }

    struct RecallCacheScope: Sendable, Equatable {
        let generation: String
        let route: RecallRoute
    }

    private struct RecallPage: Sendable {
        let key: String
        let id: String
        let encodedRow: String
    }

    actor RecallJudgmentCache {
        private var scope: RecallCacheScope?
        private var judgments: [String: Bool] = [:]

        func read(scope: RecallCacheScope, keys: [String]) -> [String: Bool] {
            if self.scope != scope {
                self.scope = scope
                judgments.removeAll(keepingCapacity: true)
            }
            return Dictionary(keys.compactMap { key in
                judgments[key].map { (key, $0) }
            }, uniquingKeysWith: { first, _ in first })
        }

        func store(scope: RecallCacheScope, judgments: [String: Bool]) {
            guard self.scope == scope else { return }
            if self.judgments.count + judgments.count > 4_096 {
                self.judgments.removeAll(keepingCapacity: true)
            }
            for (key, value) in judgments.prefix(4_096) { self.judgments[key] = value }
        }
    }

    private static let recallEncodingRecovery = """
        The recall query and evidence could not be encoded as JSON: a NativeAgent defect in this turn's input, not your memories or the model. This \
        turn's recall judgment could not run; tell the user if it repeats. Changing the selected model cannot fix it.
        """

    public func relevantRecallIDs(query: String, candidates: [MemoryManagerExistingMemory], generation: String? = nil, topK: Int? = nil, turn: Turn?) async
        -> Result<Set<String>, AfterTurnMemoryFailure> {
        let started = ProcessInfo.processInfo.systemUptime
        let candidates = topK.map { requested in
            let limit = MemoryRecallScoring.relevanceCandidateLimit(topK: requested, count: candidates.count)
            return limit == candidates.count ? candidates : Array(candidates.prefix(limit))
        } ?? candidates
        let route: RecallRoute
        switch await recallJudgmentRoute() {
        case .failure(let failure): return .failure(failure)
        case .success(let selected): route = selected
        }
        let surface = route.surface
        let payloadByteCap = route.payloadByteCap
        let routeFinished = ProcessInfo.processInfo.systemUptime
        guard payloadByteCap > 0 else { return .failure(Self.recallJudgmentFailure(.contextTooLong, route: route)) }
        guard let encodedQuery = try? JSONSerialization.data(withJSONObject: query, options: [.fragmentsAllowed]) else {
            return .failure(Self.recallJudgmentFailure(.invalidJSON, route: route))
        }
        let queryJSON = String(decoding: encodedQuery, as: UTF8.self)
        let envelopeBytes = "{\"memories\":[],\"query\":\(queryJSON)}".utf8.count
        let progress = RecallJudgmentProgress()
        let scope = generation.map { RecallCacheScope(generation: $0, route: route) }
        let result = await collectRecallJudgments(query: query, queryJSON: queryJSON, candidates: candidates, topK: topK,
            envelopeBytes: envelopeBytes, route: route, scope: scope, turn: turn, progress: progress)
        reportRecallJudgment(progress.metrics, started: started, routeFinished: routeFinished, surface: surface, payloadByteCap: payloadByteCap)
        switch result {
        case .failure(let failure): return .failure(failure)
        case .success(let completed):
            guard !Task.isCancelled else { return .failure(Self.recallJudgmentFailure(.cancelled, route: route)) }
            if let scope { await relevanceCache.store(scope: scope, judgments: completed) }
            return .success(Set(completed.filter(\.value).compactMap { progress.recordIDs[$0.key] }))
        }
    }

    private struct RecallJudgmentMetrics {
        var preparedPages = 0
        var cachedPages = 0
        var pagingMilliseconds = 0.0
        var cacheMilliseconds = 0.0
        var batchingMilliseconds = 0.0
        var providerBatches = 0
        var providerStarted: Double?
        var providerFinished: Double?
        var providerTotalMilliseconds = 0.0
        var judgedPages = 0
    }

    private final class RecallJudgmentProgress {
        var metrics = RecallJudgmentMetrics()
        var recordIDs: [String: String] = [:]
        var rankingCursor = 0, admittedPrefixCount = 0
        var next = 0
        var pageStart: String.UnicodeScalarView.Index?
        var pendingPage: RecallPage?
        var inFlight: Set<String> = []
        var admitted: Set<String> = []
        var resolved: Set<String> = []
        var exhausted: Set<String> = []
        var uncheckedCounts: [String: Int] = [:]
        var completed: [String: Bool] = [:]

        func enough(topK: Int?, candidates: [MemoryManagerExistingMemory]) -> Bool {
            guard let topK, topK > 0 else { return false }
            while rankingCursor < candidates.count, admittedPrefixCount < topK {
                let id = candidates[rankingCursor].id
                guard admitted.contains(id) || resolved.contains(id) else { return false }
                if admitted.contains(id) { admittedPrefixCount += 1 }
                rankingCursor += 1
            }
            return admittedPrefixCount >= topK
        }
    }

    private func recallJudgmentRoute() async -> Result<RecallRoute, AfterTurnMemoryFailure> {
        let router = ProviderRouter()
        let snapshot: ProviderRoutingSnapshot
        do { snapshot = try await router.checkedRoutingSnapshot() }
        catch { return .failure(.init(reason: .routingUnavailable,
            recovery: Self.judgmentRecovery(.routingUnavailable, surface: "memory", detail: error.localizedDescription), model: nil, surface: "memory")) }
        let judgment: JudgmentRoute
        do throws(AfterTurnMemoryFailure) { judgment = try Self.judgmentRoute(in: snapshot) }
        catch { return .failure(error) }
        let surface = judgment.surface
        let admission = judgment.admission
        let model = admission.modelId
        guard let provider = admission.providerId else {
            return .failure(.init(reason: .modelUnavailable,
                recovery: Self.judgmentRecovery(.modelUnavailable, surface: surface), model: model, surface: surface))
        }
        let catalog = await router.catalogContextLength(forModel: model, providerID: provider)
        guard let contextLength = catalog.contextLength else {
            return .failure(.init(reason: catalog.catalogFailure == nil ? .modelUnavailable : .provider,
                recovery: catalog.catalogFailure.map {
                    "The \(provider) catalog request failed: \($0). Refresh that provider's models in Settings, then retry this query."
                } ?? """
                    \(provider)'s model list has no context window for \(model). Refresh that provider's models in Settings or choose a listed model, \
                    then retry this query.
                    """,
                model: model, surface: surface))
        }
        let payloadByteCap = contextLength / 2 - Self.relevanceEnvelopeByteReserve
        let route = RecallRoute(snapshot: snapshot, surface: surface,
            admission: admission, payloadByteCap: payloadByteCap)
        return .success(route)
    }

    private static func recallJudgmentFailure(_ reason: AfterTurnMemoryFailure.Reason, route: RecallRoute) -> AfterTurnMemoryFailure {
        let surface = route.surface
        return .init(reason: reason, recovery: reason == .invalidJSON ? Self.recallEncodingRecovery : Self.judgmentRecovery(reason, surface: surface),
              model: route.model, surface: surface)
    }

    private func collectRecallJudgments(query: String, queryJSON: String, candidates: [MemoryManagerExistingMemory], topK: Int?,
                                        envelopeBytes: Int, route: RecallRoute, scope: RecallCacheScope?, turn: Turn?,
                                        progress: RecallJudgmentProgress) async -> Result<[String: Bool], AfterTurnMemoryFailure> {
        return await withTaskGroup(
            of: ([RecallPage], Result<Set<String>, AfterTurnMemoryFailure>, Double).self
        ) { group in
            var running = 0
            var failed: AfterTurnMemoryFailure?
            let pageLimit = max(1, min(topK ?? candidates.count, candidates.count)) * 8
            while true {
                guard !Task.isCancelled else { group.cancelAll(); return .failure(Self.recallJudgmentFailure(.cancelled, route: route)) }
                while failed == nil, running < 2, !progress.enough(topK: topK, candidates: candidates) {
                    var batch: [RecallPage]
                    switch await prepareRecallBatch(query: query, candidates: candidates, topK: topK, envelopeBytes: envelopeBytes,
                        pageLimit: pageLimit, route: route, scope: scope, progress: progress) {
                    case .failed(let reason): group.cancelAll(); return .failure(Self.recallJudgmentFailure(reason, route: route))
                    case .ready(let prepared): batch = prepared
                    }
                    if progress.enough(topK: topK, candidates: candidates) { break }
                    for page in batch where progress.admitted.contains(page.id) {
                        progress.uncheckedCounts[page.id, default: 0] -= 1
                    }
                    batch.removeAll { progress.admitted.contains($0.id) }
                    if batch.isEmpty { break }
                    let ids = Set(batch.map(\.id))
                    progress.inFlight.formUnion(ids)
                    running += 1
                    progress.metrics.providerBatches += 1
                    if progress.metrics.providerStarted == nil { progress.metrics.providerStarted = ProcessInfo.processInfo.systemUptime }
                    let rows = batch.enumerated().map { index, page in
                        page.encodedRow.replacingOccurrences(of: #""id":"0""#, with: "\"id\":\"\(index)\"")
                    }.joined(separator: ",")
                    let prompt = "{\"memories\":[\(rows)],\"query\":\(queryJSON)}"
                    let dispatched = batch
                    group.addTask {
                        let started = ProcessInfo.processInfo.systemUptime
                        let result = await relevantRecallBatch(prompt: prompt, candidates: dispatched, route: route, turn: turn)
                        return (dispatched, result, (ProcessInfo.processInfo.systemUptime - started) * 1_000)
                    }
                }
                if progress.enough(topK: topK, candidates: candidates) { group.cancelAll(); break }
                guard let (batch, result, duration) = await group.next() else {
                    if let failed { return .failure(failed) }
                    break
                }
                progress.metrics.providerFinished = ProcessInfo.processInfo.systemUptime
                progress.metrics.providerTotalMilliseconds += duration
                progress.metrics.judgedPages += batch.count
                nativeLog("Memory recall batch: duration_ms=\(Int(duration)) pages=\(batch.count)")
                running -= 1
                progress.inFlight.subtract(batch.map(\.id))
                switch result {
                case .success(let keys):
                    for page in batch {
                        progress.completed[page.key] = keys.contains(page.key)
                        if keys.contains(page.key) { progress.admitted.insert(page.id) }
                        progress.uncheckedCounts[page.id, default: 0] -= 1
                        if progress.exhausted.contains(page.id), progress.uncheckedCounts[page.id, default: 0] == 0 {
                            progress.resolved.insert(page.id)
                        }
                    }
                case .failure(let failure): failed = failed ?? failure
                }
            }
            return .success(progress.completed)
        }
    }

    private enum RecallBatchPreparation {
        case ready([RecallPage])
        case failed(AfterTurnMemoryFailure.Reason)
    }

    private static func fitsRecallTail(_ tail: ArraySlice<MemoryManagerExistingMemory>, in bytes: Int) -> Bool {
        let rowOverhead = #",{"content":"","id":"99","memory_id":""}"#.utf8.count
        let maxEscapeBytes = #"\u0000"#.utf8.count
        var remaining = bytes
        for item in tail {
            let content = item.content.utf8.count
            guard content <= memoryRecallContentCap else { return false }
            remaining -= rowOverhead + (content + item.id.utf8.count) * maxEscapeBytes
            if remaining < 0 { return false }
        }
        return true
    }

    private func prepareRecallBatch(query: String, candidates: [MemoryManagerExistingMemory], topK: Int?, envelopeBytes: Int,
                                    pageLimit: Int, route: RecallRoute, scope: RecallCacheScope?, progress: RecallJudgmentProgress) async
        -> RecallBatchPreparation {
        let payloadByteCap = route.payloadByteCap
        var batch: [RecallPage] = []
        var batchBytes = envelopeBytes
        var limit = pageLimit
        var compactPair = progress.next == 0 && progress.pageStart == nil
            && candidates.count <= 100 && candidates.count <= 2 * pageLimit
        while batch.count < limit, !progress.enough(topK: topK, candidates: candidates) {
            if let page = progress.pendingPage {
                if progress.admitted.contains(page.id) {
                    progress.uncheckedCounts[page.id, default: 0] -= 1
                    progress.pendingPage = nil
                    continue
                }
                guard !progress.inFlight.contains(page.id) else { break }
                let packingStarted = ProcessInfo.processInfo.systemUptime
                let rowBytes = page.encodedRow.utf8.count + String(batch.count).utf8.count - 1 + (batch.isEmpty ? 0 : 1)
                progress.metrics.batchingMilliseconds += (ProcessInfo.processInfo.systemUptime - packingStarted) * 1_000
                if batchBytes + rowBytes > payloadByteCap { break }
                batchBytes += rowBytes
                batch.append(page)
                progress.pendingPage = nil
                if compactPair, batch.count == pageLimit, progress.next < candidates.count,
                   Self.fitsRecallTail(candidates[progress.next...], in: payloadByteCap - batchBytes) {
                    limit += candidates.count - progress.next
                }
                continue
            }
            guard progress.next < candidates.count else { break }
            let candidate = candidates[progress.next]
            if progress.admitted.contains(candidate.id) || progress.resolved.contains(candidate.id) {
                progress.next += 1
                progress.pageStart = nil
                continue
            }
            guard !progress.inFlight.contains(candidate.id) else { break }
            let pagingStarted = ProcessInfo.processInfo.systemUptime
            let scalars = candidate.content.unicodeScalars
            let start = progress.pageStart ?? scalars.startIndex
            var length = scalars.distance(from: start,
                to: scalars.index(start, offsetBy: memoryRecallContentCap, limitedBy: scalars.endIndex) ?? scalars.endIndex)
            var end = scalars.index(start, offsetBy: length)
            var content = String(scalars[start..<end])
            var encodedRow = Data()
            while true {
                guard let data = try? JSONSerialization.data(withJSONObject:
                    ["id": "0", "memory_id": candidate.id, "content": content], options: [.sortedKeys]) else {
                    return .failed(.invalidJSON)
                }
                encodedRow = data
                if envelopeBytes + data.count <= payloadByteCap { break }
                guard length > 1 else {
                    return .failed(.contextTooLong)
                }
                length /= 2
                end = scalars.index(start, offsetBy: length)
                content = String(scalars[start..<end])
            }
            let identity = ["query": query, "id": candidate.id, "content": content, "kind": candidate.kind ?? ""]
            guard let data = try? JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]) else {
                return .failed(.invalidJSON)
            }
            let key = SHA256Hex.of(data)
            let page = RecallPage(key: key, id: candidate.id, encodedRow: String(decoding: encodedRow, as: UTF8.self))
            progress.recordIDs[key] = candidate.id
            progress.metrics.preparedPages += 1
            if end == scalars.endIndex {
                progress.exhausted.insert(candidate.id)
                progress.next += 1
                progress.pageStart = nil
            } else {
                compactPair = false
                progress.pageStart = scalars.index(end, offsetBy: -min(200, length / 2))
            }
            progress.metrics.pagingMilliseconds += (ProcessInfo.processInfo.systemUptime - pagingStarted) * 1_000
            let cacheStarted = ProcessInfo.processInfo.systemUptime
            let cached = if let scope { await relevanceCache.read(scope: scope, keys: [key])[key] } else { nil as Bool? }
            progress.metrics.cacheMilliseconds += (ProcessInfo.processInfo.systemUptime - cacheStarted) * 1_000
            if let cached {
                progress.metrics.cachedPages += 1
                progress.completed[key] = cached
                if cached { progress.admitted.insert(candidate.id) }
                if progress.exhausted.contains(candidate.id), progress.uncheckedCounts[candidate.id, default: 0] == 0 {
                    progress.resolved.insert(candidate.id)
                }
            } else {
                progress.uncheckedCounts[candidate.id, default: 0] += 1
                progress.pendingPage = page
            }
            guard !Task.isCancelled else { break }
        }
        return .ready(batch)
    }

    private func reportRecallJudgment(_ metrics: RecallJudgmentMetrics, started: Double, routeFinished: Double,
                                      surface: String, payloadByteCap: Int) {
        let elapsed = (ProcessInfo.processInfo.systemUptime - started) * 1_000
        let timings: [String: JSONValue] = [
            "duration_ms": .double(elapsed), "pages": .int(Int64(metrics.preparedPages)),
            "cached_pages": .int(Int64(metrics.cachedPages)), "provider_batches": .int(Int64(metrics.providerBatches)),
            "route_ms": .double((routeFinished - started) * 1_000),
            "paging_ms": .double(metrics.pagingMilliseconds),
            "cache_ms": .double(metrics.cacheMilliseconds),
            "batching_ms": .double(metrics.batchingMilliseconds),
            "provider_wall_ms": .double(metrics.providerStarted.flatMap { start in
                metrics.providerFinished.map { ($0 - start) * 1_000 }
            } ?? 0),
            "payload_byte_cap": .int(Int64(payloadByteCap)),
            "provider_total_ms": .double(metrics.providerTotalMilliseconds), "judged_pages": .int(Int64(metrics.judgedPages)),
        ]
        TurnTraceBus.fireFromContext(kind: "memory.recall.relevance", surface: surface, payload: .object(timings), turn: nil)
        let detail = timings.sorted { $0.key < $1.key }.map { key, value in
            switch value {
            case .double(let value): return "\(key)=\(Int(value))"
            case .int(let value): return "\(key)=\(value)"
            default: return key
            }
        }.joined(separator: " ")
        nativeLog("Memory recall relevance: \(detail)")
    }

    private static let relevanceEnvelopeByteReserve = 947

    private static var relevanceSystem: String {
        get throws { try completionPolicy("recall-selection", section: "system") }
    }

    private func relevantRecallBatch(prompt: String, candidates: [RecallPage], route: RecallRoute, turn: Turn?) async
        -> Result<Set<String>, AfterTurnMemoryFailure> {
        let surface = route.surface
        let model = route.model
        func failed(_ reason: AfterTurnMemoryFailure.Reason) -> Result<Set<String>, AfterTurnMemoryFailure> {
            .failure(.init(reason: reason, recovery: Self.judgmentRecovery(reason, surface: surface),
                           model: model, surface: surface))
        }
        guard !Task.isCancelled else { return failed(.cancelled) }
        guard prompt.utf8.count <= route.payloadByteCap else { return failed(.contextTooLong) }
        let response: String
        do {
            var call = LLMCall(turn: turn, surface: surface, purpose: "recall_judge")
            call.admission = try route.admission.modelAdmission
            let system = try Self.relevanceSystem
            call.systemSegments = SystemPromptSegments(stable: system, dynamic: "")
            call.memoryPolicyScope = .recallJudge
            response = try await makeLLMClient().complete(
                prompt: prompt, system: system, model: model, tools: nil,
                call: call)
        } catch {
            let failure = ProviderFailure.classify(error)
            return .failure(.init(reason: Self.reason(error, cause: failure),
                recovery: Self.judgmentRecovery(Self.reason(error, cause: failure), surface: surface, detail: ProviderFailure.diagnosticDescription(error)),
                model: model, surface: surface))
        }
        guard !Task.isCancelled else { return failed(.cancelled) }
        guard let object = try? JSONValue.decodeCompletion(response, as: [String: JSONValue].self),
              let ids = object["relevant_ids"]?.foundationObject as? [String],
              Set(ids).isSubset(of: Set(candidates.indices.map { String($0) }))
        else { return failed(.invalidJSON) }
        return .success(Set(ids.compactMap { Int($0).map { candidates[$0].key } }))
    }

}
