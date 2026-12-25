import Dispatch
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `ContextStageTrace.swift` | Accumulate repeated context stages before reporting milliseconds, keeping explicit timings and recall outcomes |

enum ContextStageName: String, CaseIterable, Sendable {
    case contextFlowAttention = "contextFlow.attention"
    case contextFlowPrepare = "contextFlow.prepare"
    case personaCompile = "persona.compile"
    case remPinsRead = "rem_pins.read"
    case memoryRecall = "memory.recall"
    case toolsNames = "tools.names"
    case toolsSchemas = "tools.schemas"
    case promptRender = "prompt.render"
    case contextClockRuntime = "context.clock_runtime"
    case factsClockNotes = "context.facts.clock_notes"
    case factsContacts = "context.facts.contacts"
    case factsGlance = "context.facts.glance"
    case factsPlace = "context.facts.place"
    case factsJoin = "context.facts.join"
    case factsArrivals = "context.facts.arrivals"
    case factsRuntime = "context.facts.runtime"
    case promptRead = "history.prompt_read"
    case recallQuery = "history.recall_query"
    case contextBase = "context.base"
    case prepare = "history.prepare"
    case render = "history.render"
    case checkpoint = "turn.checkpoint"
    case historyContext = "turn.history_context"
    case historyContextReturn = "turn.history_context.return"
    case historyBuild = "history.build"
    case historyEntry = "history.entry"
    case historyBudget = "history.budget"
    case historyQuietHours = "history.quiet_hours"
    case promptReadOwn = "history.prompt_read.own"
    case weaveOwn = "history.weave.own"
    case weaveRead = "history.weave.read"
    case weaveTrust = "history.weave.trust"
    case weaveMoments = "history.weave.moments"
    case weaveOrder = "history.weave.order"
    case historyOpening = "history.opening"
    case historyJoin = "history.join"
    case historyStrand = "history.strand"
    case historyExchanges = "history.exchanges"
    case contextBaseReturn = "context.base.return"
    case historyAdmission = "history.admission"
    case historyWorld = "history.world"
    case factsCompose = "context.facts.compose"
    case contextBudget = "context.budget"
    case queryEmbeddingStart = "contextFlow.query_embedding_start"
    case contextFlowMode = "contextFlow.mode"
    case recallGate = "memory.recall_gate"
    case queryEmbeddingWait = "contextFlow.query_embedding_wait"
    case userCore = "memory.user_core"
    case toolsCatalog = "tools.catalog"
    case intentions = "context.intentions"
    case intentionsAudience = "context.intentions.audience"
    case episodic = "context.episodic"
    case episodicJoin = "context.episodic.join"
    case body = "context.body"
    case openingJoin = "context.opening.join"
    case cognitionJoin = "turn.cognition_join"
    case cognitiveAppend = "turn.cognitive_append"
    case turnPart = "turn.part_open"
    case contextSnapshot = "turn.context_snapshot"
    case toolCodec = "turn.tool_codec"
    case prefixSeed = "turn.prefix_seed"
    case sentContextPersist = "turn.sent_context_persist"
    case prefixTelemetry = "turn.prefix_telemetry"
    case dispatchRemainder = "turn.dispatch_remainder"
}

enum ContextStageEmissionName: String, CaseIterable, Sendable {
    case memoryPromotion = "memory.promotion"
}

enum MemoryRecallTraceOutcome: Sendable, Equatable {
    case notConfigured
    case contextFlow(hitCount: Int)
    case succeeded(hitCount: Int)
    case failed(errorType: String)
    case unknown

    func payload(injectedHitCount: Int) -> JSONValue {
        var object: [String: JSONValue] = [
            "injectedHitCount": .int(Int64(max(0, injectedHitCount))),
        ]
        switch self {
        case .notConfigured:
            object["outcome"] = .string("notConfigured")
        case .contextFlow(let hitCount):
            object["outcome"] = .string("contextFlow")
            object["retrievedHitCount"] = .int(Int64(max(0, hitCount)))
        case .succeeded(let hitCount):
            let boundedHitCount = max(0, hitCount)
            object["outcome"] = .string(boundedHitCount == 0 ? "zeroHits" : "hits")
            object["retrievedHitCount"] = .int(Int64(boundedHitCount))
        case .failed(let errorType):
            object["outcome"] = .string("error")
            object["errorType"] = .string(errorType)
        case .unknown:
            object["outcome"] = .string("unknown")
        }
        return .object(object)
    }
}

struct ContextStageTrace: Sendable {
    private let turn: Turn?
    private let startedNs: UInt64
    private let root: ContextStageName?
    private var reportedMs: [String: Int64] = [:]
    private var spanNs: [String: UInt64] = [:]
    private var stepNs: [String: [String: UInt64]] = [:]
    private var counts: [String: Int64] = [:]
    private var flags: [String: Bool] = [:]
    private var labels: [String: String] = [:]
    private(set) var memoryRecallOutcome: MemoryRecallTraceOutcome?
    private var injectedMemoryIDs: [String]?

    init(turn: Turn?, partitioning root: ContextStageName? = nil, startedNs: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        self.turn = turn
        self.root = root
        self.startedNs = startedNs
    }

    mutating func measure<T>(
        _ name: ContextStageName,
        of parent: ContextStageName? = nil,
        _ work: () async throws -> T
    ) async rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            let value = try await work()
            record(name, since: start, of: parent)
            return value
        } catch {
            record(name, since: start, of: parent)
            throw error
        }
    }

    mutating func record(
        _ name: ContextStageName,
        since startNs: UInt64,
        until endNs: UInt64 = DispatchTime.now().uptimeNanoseconds,
        of parent: ContextStageName? = nil
    ) {
        keep(name, nanoseconds: endNs &- startNs, of: parent)
    }

    mutating func record(_ name: ContextStageName, nanoseconds: UInt64, of parent: ContextStageName? = nil) {
        keep(name, nanoseconds: nanoseconds, of: parent)
    }

    private mutating func keep(_ name: ContextStageName, nanoseconds: UInt64, of parent: ContextStageName?) {
        spanNs[name.rawValue, default: 0] &+= nanoseconds
        if let parent { stepNs[parent.rawValue, default: [:]][name.rawValue, default: 0] &+= nanoseconds }
    }

    mutating func take(_ other: ContextStageTrace) {
        for (name, nanoseconds) in other.spanNs { spanNs[name, default: 0] &+= nanoseconds }
        for (parent, steps) in other.stepNs { stepNs[parent, default: [:]].merge(steps) { $0 &+ $1 } }
        reportedMs.merge(other.reportedMs) { _, new in new }
        counts.merge(other.counts) { _, new in new }
        flags.merge(other.flags) { _, new in new }
        labels.merge(other.labels) { _, new in new }
    }

    mutating func setMicroseconds(_ name: ContextStageName, microseconds: Int64) {
        let bounded = max(0, microseconds)
        setTiming(name, milliseconds: bounded == 0 ? 0 : (bounded + 999) / 1_000)
        counts[name.rawValue + "Micros"] = bounded
    }

    mutating func recordMicroseconds(_ name: ContextStageName, since startNs: UInt64, of parent: ContextStageName? = nil) {
        let elapsedNs = DispatchTime.now().uptimeNanoseconds &- startNs
        setMicroseconds(name, microseconds: Int64(clamping: elapsedNs / 1_000))
        keep(name, nanoseconds: elapsedNs, of: parent)
    }

    mutating func setTiming(_ name: ContextStageName, milliseconds: Int64) {
        reportedMs[name.rawValue] = max(0, milliseconds)
    }

    mutating func setCount(_ key: String, _ value: Int) {
        counts[key] = Int64(max(0, value))
    }

    mutating func setCount(_ key: String, _ value: Int64) {
        counts[key] = max(0, value)
    }

    mutating func setFlag(_ key: String, _ value: Bool) {
        flags[key] = value
    }

    mutating func setLabel(_ key: String, _ value: String) {
        labels[key] = String(value.prefix(500))
    }

    mutating func setMemoryRecallOutcome(_ outcome: MemoryRecallTraceOutcome) {
        memoryRecallOutcome = outcome
    }

    mutating func setInjectedMemoryIDs(_ ids: [String]) {
        injectedMemoryIDs = ids
        counts["memory.recallHits"] = Int64(ids.count)
    }

    @discardableResult
    func emit(kind: String, surface: String, closedAt endNs: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Int64 {
        var stageObject = spanNs.mapValues { JSONValue.int(Int64(clamping: $0 / 1_000_000)) }
        for (name, milliseconds) in reportedMs { stageObject[name] = .int(milliseconds) }
        let totalNs = endNs &- startedNs
        let totalMs = Int64(totalNs / 1_000_000)
        var payload: [String: JSONValue] = [
            "totalMs": .int(totalMs),
            "preparationMs": .int(totalMs),
            "stageMs": .object(stageObject),
            "counts": .object(counts.mapValues(JSONValue.int)),
            "flags": .object(flags.mapValues(JSONValue.bool)),
            "labels": .object(labels.mapValues(JSONValue.string)),
            "stageCount": .int(Int64(stageObject.count)),
        ]
        if !stepNs.isEmpty {
            payload["totalNs"] = .int(Int64(clamping: totalNs))
            payload["partitionNs"] = .object(partitionPayload(totalNs: totalNs))
        }
        if let injectedMemoryIDs {
            payload["injectedMemoryIds"] = .array(injectedMemoryIDs.map(JSONValue.string))
        }
        if let memoryRecallOutcome {
            payload["memoryRecall"] = memoryRecallOutcome.payload(
                injectedHitCount: Int(counts["memory.recallHits"] ?? 0)
            )
        }
        TurnTraceBus.fireFromContext(
            kind: kind,
            surface: surface,
            payload: .object(payload),
            turn: turn
        )
        return totalMs
    }

    private func partitionPayload(totalNs: UInt64) -> [String: JSONValue] {
        stepNs.reduce(into: [:]) { partition, entry in
            let (parent, steps) = entry
            var object = steps.mapValues { JSONValue.int(Int64(clamping: $0)) }
            let whole: UInt64? = parent == root?.rawValue ? totalNs : spanNs[parent]
            if let whole {
                let named = steps.values.reduce(UInt64(0)) { $0 &+ $1 }
                object[parent + ".other"] = .int(Int64(clamping: whole) &- Int64(clamping: named))
            }
            partition[parent] = .object(object)
        }
    }

    static func emitStage(
        name: ContextStageEmissionName,
        elapsedMs: Int64,
        surface: String,
        counts: [String: Int64] = [:],
        flags: [String: Bool] = [:],
        labels: [String: String] = [:],
        turn: Turn?
    ) {
        TurnTraceBus.fireFromContext(
            kind: "context.stage",
            surface: surface,
            payload: .object([
                "schema": .string("context.stage.v1"),
                "stage": .string(name.rawValue),
                "elapsedMs": .int(max(0, elapsedMs)),
                "counts": .object(counts.mapValues { .int(max(0, $0)) }),
                "flags": .object(flags.mapValues(JSONValue.bool)),
                "labels": .object(labels.mapValues(JSONValue.string)),
            ]),
            turn: turn
        )
    }
}
