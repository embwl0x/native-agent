import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore

// Blueprint: | `PromptPrefixHealthCheck.swift` | `PromptPrefixHealthCheck`: measured prefix/cache health from turn and provider evidence; Anthropic turns are judged against the sealed prefix, including when a hidden turn extends the last assistant message, every other provider's new turns against the previous turn's first input |


public struct PromptPrefixHealthCheck: TurnEvidenceDoctorCheck {
    public let id: String = "prompt_prefix_health"
    public let title: String = "Prompt Prefix Cache"

    private let root: URL
    private let cache: DoctorScanCache

    private static let personTurnSurfaces: Set<String> = ["chat", "ios", "telegram", "slack"]
    private let maximumNamedTurns = 5
    private let toleratedPerSessionDay = 1
    private let minimumAnthropicHitPercent = 50.0
    private let minimumHitRateTurns = 10
    private let minimumCacheInputTokens = 2_048
    private let cacheTTLSeconds: TimeInterval = 3_600
    private let automaticCacheSeconds: TimeInterval = 300
    private let automaticJudgedInputTokens = 30_000

    public init(
        root: URL = defaultDataRoot(),
        cacheTTL: TimeInterval = 60
    ) {
        self.root = root
        self.cache = DoctorScanCache(ttl: cacheTTL)
    }


    private struct TurnObservation {
        var sessionId: String
        var turnId: String
        var at: Date
        var cacheRead: Int?
        var cacheCreation: Int?
        var historyContextWindow: String?
        var openingModel: String?
        var firstDifference: [String: JSONValue]?
        var prefixDigests: [String]? = nil
        var volatileChars: Int?
        var toolFingerprint: String?
        var stableFingerprint: String?
        var provider: String = "unknown"
        var inputTokens: Int = 0
        var additiveInputCounters: Bool = false

        func extendsOpenTail(of previous: Self) -> Bool {
            guard let openingModel, !openingModel.isEmpty, openingModel == previous.openingModel,
                  let historyContextWindow, historyContextWindow == previous.historyContextWindow,
                  let stableFingerprint, !stableFingerprint.isEmpty, stableFingerprint == previous.stableFingerprint,
                  let toolFingerprint, !toolFingerprint.isEmpty, toolFingerprint == previous.toolFingerprint,
                  let now = prefixDigests, let before = previous.prefixDigests, !before.isEmpty, now.count == before.count,
                  let firstDifference, firstDifference["part"] == .string("messages"),
                  firstDifference["before"]?.intValue == before.count + 1,
                  firstDifference["count"]?.intValue == now.count + 1,
                  firstDifference["index"]?.intValue == before.count - 1 else { return false }
            return now.dropLast().elementsEqual(before.dropLast()) && now.last != before.last
        }
    }

    private struct ProviderTokens {
        var read: Int?
        var total = 0

        var hitPercent: Double? {
            guard let read, total > 0 else { return nil }
            return Double(read) / Double(total) * 100
        }
    }

    public func run(fresh: Bool) async -> CheckResult {
        await cache.read(fresh: fresh) { await measure(now: $0) }
    }


    private func measure(now moment: Date) async -> CheckResult {
        let scan = PrefixScan()

        guard let window = DoctorWindowFloor.resolve(root: root, now: moment) else {
            return DoctorWindowFloor.unread(root: root, id: id, title: title)
        }
        let summary: TurnTraceScanSummary
        do {
            summary = try await TurnTraceWindowReader.scan(
                root: root,
                now: moment,
                floor: window.floor,
                kinds: ["llm.call", "context.snapshot", "turn.bookkeeping.summary"]
            ) { row in
                observe(row, into: scan)
            }
        } catch {
            return CheckResult(source: TurnTraceWindowReader.source,
                id: id, title: title, status: "fail",
                detail: "The experience record could not be read, so prefix-cache health is unmeasured \(window.describedAs): \(error).",
                harm: "Prefix reuse problems cannot be diagnosed from the saved turns.")
        }

        if let unmeasured = requireEligibleCalls(scan, summary: summary, window: window) { return unmeasured }
        if let overflow = tallyProviderTokens(scan, window: window) { return overflow }
        judgeSessions(scan)
        return report(scan, summary: summary, window: window)
    }


    private final class PrefixScan {
        var v2FirstCalls: [String: TurnObservation] = [:]
        var callsByTurn: [String: [TurnObservation]] = [:]
        var hiddenInputs = Set<String>()
        var openTails = 0
        var toolFingerprints: [String: String] = [:]
        var v2CallCount = 0
        var unshapedCallCount = 0
        var ignoredSurfaces = 0
        var ignoredSmallCalls = 0
        var shapeLine = ""
        var providerTokens: [String: ProviderTokens] = [:]
        var explainedMidTurnMisses = 0
        var sessions: [String: [TurnObservation]] = [:]
        var coldTurns: [String] = []
        var driftTurns: [String] = []
        var driftExplainedByTools = 0
        var creationBreaks: [(turnId: String, tokens: Int)] = []
        var unjudgedFirstCalls = 0
        var unmeasuredPrefixPairs = 0
        var exemptSlid = 0
        var exemptToolChange = 0
        var exemptExpired = 0
        var automaticTurns: [String: (judged: Int, missed: Int)] = [:]
        var exemptStableChange = 0
        var violationsPerSessionDay: [String: Int] = [:]
        var volatileSamples: [Int] = []
    }

    private func observe(_ row: TurnTraceEvent, into scan: PrefixScan) {
        let payload = row.payload.objectValue ?? [:]
        switch row.kind {
        case "turn.bookkeeping.summary":
            if payload["flags"]?.objectValue?["transcript.skippedHiddenSave"] == .bool(true) {
                scan.hiddenInputs.insert(row.turnId)
            }
        case "context.snapshot":
            if let sha = payload["toolSchemaFingerprintSHA256"]?.stringValue,
               !row.turnId.isEmpty {
                scan.toolFingerprints[row.turnId] = sha
            }
        case "llm.call":
            let surface = payload["surface"]?.stringValue ?? row.surface
            guard let surface, Self.personTurnSurfaces.contains(surface) else {
                scan.ignoredSurfaces += 1
                return
            }
            let provider = payload["provider"]?.stringValue ?? "unknown"
            let additive = LLMUsage.persistedAdditiveInputCounters(payload["additiveInputCounters"], provider: provider)
            let usage = LLMUsage(
                inputTokens: payload["inputTokens"]?.intValue,
                cacheReadInputTokens: payload["cacheReadInputTokens"]?.intValue,
                cacheCreationInputTokens: payload["cacheCreationInputTokens"]?.intValue,
                additiveInputCounters: additive
            )
            let input = usage.logicalInputTokens()
            guard payload["requestShape"]?.stringValue != "unmeasured" || input != nil else { return }
            if let input, input < minimumCacheInputTokens {
                scan.ignoredSmallCalls += 1
                return
            }
            let shape = payload["shapeVersion"]?.stringValue
            switch shape {
            case "v2Prefix":
                scan.v2CallCount += 1
            default:
                scan.unshapedCallCount += 1
                if provider.lowercased().contains("anthropic") { return }
            }

            guard !row.turnId.isEmpty else { return }
            let observation = TurnObservation(
                sessionId: row.sessionId ?? "unknown",
                turnId: row.turnId,
                at: row.ts,
                cacheRead: payload["cacheReadInputTokens"]?.intValue,
                cacheCreation: payload["cacheCreationInputTokens"]?.intValue,
                historyContextWindow: payload["historyContextWindow"]?.stringValue,
                openingModel: payload["purpose"] == .string("turn") && payload["status"] == .string("ok")
                    && payload["prefixBaseline"] != .string("previousAttempt")
                    && payload["volatileDelivery"] == .string("userLeadingBlock") ? payload["model"]?.stringValue : nil,
                firstDifference: payload["firstDifference"]?.objectValue,
                prefixDigests: payload["prefixMessageDigests"]?.arrayValue.map { _ in JSONValue.stringArray(payload["prefixMessageDigests"]) },
                volatileChars: payload["volatileBlockChars"]?.intValue,
                toolFingerprint: payload["component.toolsSHA256"]?.stringValue,
                stableFingerprint: payload["component.stablePrefixSHA256"]?.stringValue,
                provider: provider,
                inputTokens: payload["inputTokens"]?.intValue ?? 0,
                additiveInputCounters: additive
            )
            scan.callsByTurn[row.turnId, default: []].append(observation)
            if let existing = scan.v2FirstCalls[row.turnId], existing.at <= observation.at { return }
            scan.v2FirstCalls[row.turnId] = observation
        default:
            return
        }
    }

    private func requireEligibleCalls(_ scan: PrefixScan, summary: TurnTraceScanSummary, window: DoctorMeasurementWindow) -> CheckResult? {
        let coverageDetail = summary.coverageDetail

        let shapeLine = shapeMixLine(
            v2: scan.v2CallCount, unshaped: scan.unshapedCallCount
        ) + "; ignored \(scan.ignoredSurfaces) calls outside the user-turn doors and \(scan.ignoredSmallCalls) user-turn calls"
            + " below \(minimumCacheInputTokens) input tokens (too small to judge cache reuse)"
        scan.shapeLine = shapeLine

        if summary.isEmptyFeed {
            return CheckResult(source: TurnTraceWindowReader.source,
                id: id, title: title, status: "unmeasured",
                detail: "UNMEASURED \(window.describedAs) — no matching trace details were recorded,"
                    + " so prefix-cache health has not been observed; \(shapeLine)\(coverageDetail).",
                repair: nil
            )
        }
        guard !scan.v2FirstCalls.isEmpty else {
            return CheckResult(source: TurnTraceWindowReader.source,
                id: id, title: title, status: summary.standing("unmeasured"),
                detail: "UNMEASURED \(window.describedAs) — \(summary.eventsRead) event(s) read in window, but not"
                    + " one eligible chat call used the current prompt format, so prefix reuse cannot be measured; \(shapeLine)\(coverageDetail).",
                human_action: summary.recovery
            )
        }

        for (turnId, sha) in scan.toolFingerprints where scan.v2FirstCalls[turnId]?.toolFingerprint == nil {
            scan.v2FirstCalls[turnId]?.toolFingerprint = sha
        }
        return nil
    }

    private func tallyProviderTokens(_ scan: PrefixScan, window: DoctorMeasurementWindow) -> CheckResult? {
        for calls in scan.callsByTurn.values {
            let ordered = calls.sorted { $0.at < $1.at }
            for (index, call) in ordered.enumerated() {
                let changed: Bool
                if index > 0 {
                    let previous = ordered[index - 1]
                    func differs(_ current: String?, _ before: String?) -> Bool {
                        guard let current, !current.isEmpty, let before, !before.isEmpty else { return false }
                        return current != before
                    }
                    changed = differs(call.toolFingerprint, previous.toolFingerprint)
                        || differs(call.stableFingerprint, previous.stableFingerprint)
                } else {
                    changed = false
                }
                if changed, call.cacheRead == 0 {
                    scan.explainedMidTurnMisses += 1
                    continue
                }
                var tokens = scan.providerTokens[call.provider] ?? ProviderTokens()
                let logical = LLMUsage(inputTokens: call.inputTokens,
                    cacheReadInputTokens: call.cacheRead,
                    cacheCreationInputTokens: call.cacheCreation,
                    additiveInputCounters: call.additiveInputCounters).logicalInputTokens() ?? 0
                let total = tokens.total.addingReportingOverflow(logical)
                let read = (tokens.read ?? 0).addingReportingOverflow(call.cacheRead ?? 0)
                guard !total.overflow, !read.overflow else {
                    return CheckResult(source: TurnTraceWindowReader.source, id: id, title: title, status: "fail",
                        detail: """
                            UNMEASURED \(window.describedAs) — provider \(call.provider) token totals exceed the supported integer range at turn \
                            \(call.turnId), session \(call.sessionId), timestamp \(call.at). Inspect the retained llm.call usage receipts.
                            """)
                }
                tokens.total = total.partialValue
                if call.cacheRead != nil { tokens.read = read.partialValue }
                scan.providerTokens[call.provider] = tokens
            }
        }
        return nil
    }

    private func judgeSessions(_ scan: PrefixScan) {
        for observation in scan.v2FirstCalls.values {
            scan.sessions[observation.provider + "|" + observation.sessionId, default: []].append(observation)
        }
        for key in scan.sessions.keys {
            scan.sessions[key]?.sort { $0.at < $1.at }
        }

        for (sessionId, turns) in scan.sessions {
            for (index, turn) in turns.enumerated() {
                if let chars = turn.volatileChars { scan.volatileSamples.append(chars) }
                guard index > 0 else { continue }
                if turn.cacheRead == nil { scan.unjudgedFirstCalls += 1 }
                let previous = turns[index - 1]
                guard turn.provider.lowercased().contains("anthropic") else {
                    let last = (scan.callsByTurn[previous.turnId] ?? [previous]).max { $0.at < $1.at } ?? previous
                    if let read = turn.cacheRead, previous.inputTokens >= automaticJudgedInputTokens,
                       turn.at.timeIntervalSince(last.at) <= automaticCacheSeconds, turn.toolFingerprint == previous.toolFingerprint,
                       turn.historyContextWindow == previous.historyContextWindow {
                        scan.automaticTurns[turn.provider, default: (0, 0)].judged += 1
                        if Double(read) * 100 < Double(previous.inputTokens) * minimumAnthropicHitPercent {
                            scan.automaticTurns[turn.provider, default: (0, 0)].missed += 1
                        }
                    }
                    continue
                }
                let recollectionChanged = turn.historyContextWindow != nil
                    && previous.historyContextWindow != nil
                    && turn.historyContextWindow != previous.historyContextWindow
                let toolsChanged: Bool = {
                    guard let now = turn.toolFingerprint, let before = previous.toolFingerprint
                    else { return false }
                    return now != before
                }()
                let bucket = "\(sessionId)|\(TurnTracePersistLane.dayString(from: turn.at))"
                var violated = false
                let previousLast = (scan.callsByTurn[previous.turnId] ?? [previous]).max { $0.at < $1.at } ?? previous
                let shared = turn.prefixDigests?.isEmpty == true ? previous : previousLast
                let openTail = previous.cacheRead != nil && scan.hiddenInputs.contains(previous.turnId) && scan.hiddenInputs.contains(turn.turnId)
                    && turn.extendsOpenTail(of: previous)
                if openTail { scan.openTails += 1 }
                let cachedBefore = openTail ? (previous.cacheRead ?? 0) : (shared.cacheRead ?? 0) + (shared.cacheCreation ?? 0)
                let rebuilt = turn.cacheRead.map { $0 == 0 || Double($0) * 100 < Double(cachedBefore) * minimumAnthropicHitPercent } ?? false
                if rebuilt, turn.at.timeIntervalSince(previousLast.at) > cacheTTLSeconds {
                    scan.exemptExpired += 1
                    continue
                }
                if rebuilt, let now = turn.stableFingerprint, let before = previousLast.stableFingerprint, now != before {
                    scan.exemptStableChange += 1
                    continue
                }

                if recollectionChanged {
                    scan.exemptSlid += 1
                } else if toolsChanged {
                    scan.exemptToolChange += 1
                } else if let read = turn.cacheRead {
                    if read == 0 {
                        scan.coldTurns.append(turn.turnId)
                        violated = true
                    }
                }

                let prefixMoved: Bool? = {
                    if let now = turn.prefixDigests, let before = previous.prefixDigests {
                        return !openTail && !now.starts(with: before)
                    }
                    return nil
                }()
                if prefixMoved == nil { scan.unmeasuredPrefixPairs += 1 }
                if prefixMoved == true, !recollectionChanged {
                    if toolsChanged {
                        scan.driftExplainedByTools += 1
                    } else {
                        scan.driftTurns.append(turn.turnId)
                        violated = true
                    }
                }

                if rebuilt, turn.cacheRead != 0, !recollectionChanged, !toolsChanged {
                    scan.creationBreaks.append((turn.turnId, cachedBefore - (turn.cacheRead ?? 0)))
                    violated = true
                }

                if violated { scan.violationsPerSessionDay[bucket, default: 0] += 1 }
            }
        }
    }

    private func report(_ scan: PrefixScan, summary: TurnTraceScanSummary, window: DoctorMeasurementWindow) -> CheckResult {
        let v2FirstCalls = scan.v2FirstCalls, coldTurns = scan.coldTurns, driftTurns = scan.driftTurns
        let creationBreaks = scan.creationBreaks, unjudgedFirstCalls = scan.unjudgedFirstCalls
        let unmeasuredPrefixPairs = scan.unmeasuredPrefixPairs
        let excess = scan.violationsPerSessionDay.values.reduce(0) {
            $0 + max(0, $1 - toleratedPerSessionDay)
        }

        var providerLines: [String] = []
        var anthropicBelowFloor: [String] = []
        for (provider, tokens) in scan.providerTokens.sorted(by: { $0.key < $1.key }) {
            guard let hit = tokens.hitPercent else {
                providerLines.append("\(provider)=cache usage unreported")
                continue
            }
            providerLines.append(String(format: "%@=%.1f%%", provider, hit))
            let turns = v2FirstCalls.values.filter { $0.provider == provider }.count
            if provider.lowercased().contains("anthropic"), turns >= minimumHitRateTurns, hit < minimumAnthropicHitPercent {
                anthropicBelowFloor.append(String(format: "%@ (%.0f%%)", provider, hit))
            }
        }

        var parts: [String] = []
        parts.append(
            "\(window.describedAs): \(v2FirstCalls.count) eligible chat turn(s) across"
                + " \(scan.sessions.count) session(s) over \(summary.observedDays) day(s) with matching events"
        )
        parts.append(summary.windowCovered)
        parts.append(
            coldTurns.isEmpty
                ? "0 cold non-first Anthropic turns"
                : "\(coldTurns.count) non-first Anthropic turn(s) read 0 cache tokens"
                    + " (\(nameTurns(coldTurns)))"
        )
        parts.append(
            driftTurns.isEmpty
                ? "no unexplained Anthropic prefix changes among measured receipt pairs"
                : "\(driftTurns.count) unexplained prefix receipt change(s)"
                    + " (\(nameTurns(driftTurns)))"
        )
        if scan.openTails > 0 {
            parts.append("\(scan.openTails) hidden turn(s) extended the last assistant message, judged against the preceding opening’s cache read")
        }
        if !creationBreaks.isEmpty {
            let named = creationBreaks
                .sorted { $0.tokens > $1.tokens }
                .prefix(maximumNamedTurns)
                .map { "\($0.turnId)=\($0.tokens)" }
                .joined(separator: ", ")
            let overflow = creationBreaks.count - min(maximumNamedTurns, creationBreaks.count)
            parts.append(
                "\(creationBreaks.count) non-first turn(s) read under \(Int(minimumAnthropicHitPercent))% of the prefix"
                    + " expected from cache (not reused: \(named)\(overflow > 0 ? ", +\(overflow) more" : ""))"
            )
        } else {
            parts.append("no partial Anthropic cache read fell below the expected reuse rate")
        }
        parts.append(volatileLine(scan.volatileSamples))
        parts.append(scan.shapeLine)
        parts.append("\(scan.explainedMidTurnMisses) mid-turn cache misses explained by changed tools or stable instructions (excluded from the cache reuse rate)")
        if !providerLines.isEmpty {
            parts.append(
                "cache hit% by provider over eligible rows: " + providerLines.joined(separator: ", ")
                    + " (OpenAI: cached/input, automatic prefix caching; Anthropic: read/(uncached+read+created), explicit breakpoints; 100% is not the target)"
                    + (v2FirstCalls.count < minimumHitRateTurns
                        ? " — below the \(minimumHitRateTurns)-turn floor, so the rate is"
                            + " MEASURED but NOT judged"
                        : "")
            )
        }
        if scan.exemptSlid > 0 || scan.exemptToolChange > 0 || scan.driftExplainedByTools > 0 || scan.exemptExpired > 0 || scan.exemptStableChange > 0 {
            parts.append(
                "exempt: \(scan.exemptSlid) recollection change, \(scan.exemptToolChange) tool-array change,"
                    + " \(scan.driftExplainedByTools) fingerprint change explained by a tool-array change,"
                    + " \(scan.exemptExpired) after the 1h cache expired, \(scan.exemptStableChange) after a changed stable system block"
            )
        }
        if unjudgedFirstCalls > 0 {
            parts.append(
                "\(unjudgedFirstCalls) non-first turn(s) reported no cacheReadInputTokens at all"
                    + " and were UNJUDGED rather than counted as zero"
            )
        }
        if unmeasuredPrefixPairs > 0 {
            parts.append("\(unmeasuredPrefixPairs) Anthropic turn pair(s) lack prefix digest receipts; prefix stability is unmeasured for those pairs")
        }
        parts.append(contentsOf: summary.coverageParts)

        var automaticMissing: [String] = []
        for (provider, turns) in scan.automaticTurns.sorted(by: { $0.key < $1.key }) {
            parts.append("\(provider): \(turns.missed) of \(turns.judged) new turn(s) followed a turn whose first input was at least"
                + " \(automaticJudgedInputTokens) tokens, with the same tools and history window, within \(Int(automaticCacheSeconds / 60)) min"
                + " of its last call, and read under \(Int(minimumAnthropicHitPercent))% of that input from cache")
            if turns.judged >= minimumHitRateTurns, turns.missed * 2 > turns.judged { automaticMissing.append(provider) }
        }
        var status = "ok"
        var humanAction: String? = nil
        if excess > 0 {
            status = "fail"
            parts.append(
                "\(excess) violation(s) above the tolerance of \(toleratedPerSessionDay)"
                    + " per session per day"
            )
            humanAction = """
                Correct NativeAgent's prompt assembly so the identity block remains a strict prefix of the stable block and one cache \
                breakpoint sits at the end of the stable mass (v2Prefix).
                """
        } else if !anthropicBelowFloor.isEmpty {
            status = "warn"
            parts.append(
                "Anthropic lane(s) below the \(Int(minimumAnthropicHitPercent))% floor:"
                    + " \(anthropicBelowFloor.joined(separator: ", "))"
            )
            humanAction = """
                Review NativeAgent's prompt assembly using volatileBlockChars and the stable mass for the affected Anthropic sessions to \
                correct repeated prefix rebuilds.
                """
        } else if !automaticMissing.isEmpty {
            status = "warn"
            humanAction = """
                Read prefixBaseline and firstDifference on the affected provider's llm.call rows. Compare openings across turns and \
                later requests with the previous attempt in the same turn. Fit the request to that provider's cache rule there.
                """
        } else if unjudgedFirstCalls > 0 || unmeasuredPrefixPairs > 0 {
            status = "unmeasured"
        }
        status = summary.standing(status)

        return CheckResult(source: TurnTraceWindowReader.source,
            id: id, title: title, status: status,
            detail: parts.joined(separator: "; ") + ".",
            harm: DoctorSafeRepairPolicy.isAdverse(status) ? "Repeated prompt processing uses extra provider time and tokens." : nil,
            human_action: humanAction ?? summary.recovery,
            owner: DoctorSafeRepairPolicy.isAdverse(status) ? .builder : nil
        )
    }


    private func nameTurns(_ turns: [String]) -> String {
        let named = turns.prefix(maximumNamedTurns).joined(separator: ", ")
        let overflow = turns.count - min(maximumNamedTurns, turns.count)
        return named + (overflow > 0 ? ", +\(overflow) more" : "")
    }

    private func shapeMixLine(v2: Int, unshaped: Int) -> String {
        return "shape mix over the window: v2Prefix=\(v2) call(s),"
            + " no shapeVersion field=\(unshaped)"
    }

    private func volatileLine(_ samples: [Int]) -> String {
        guard !samples.isEmpty else {
            return "volatileBlockChars UNMEASURED (no v2 turn reported the field)"
        }
        let sorted = samples.sorted()
        func percentile(_ p: Double) -> Int {
            let index = Int((Double(sorted.count - 1) * p).rounded())
            return sorted[max(0, min(sorted.count - 1, index))]
        }
        return "volatileBlockChars p50=\(percentile(0.5)) p95=\(percentile(0.95))"
            + " over \(sorted.count) sample(s)"
    }
}
