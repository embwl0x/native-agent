import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `PromptPrefixHealthCheck.swift` | `PromptPrefixHealthCheck`: what a conversation already sent is read back, not paid again. Every conversation's calls are compared with the call before it while the provider still keeps it, and the costliest conversations are named |

public struct PromptPrefixHealthCheck: TurnEvidenceDoctorCheck {
    public let id: String = "prompt_prefix_health"
    public let title: String = "Prompt Prefix Cache"

    private let root: URL
    private let cache: DoctorScanCache

    private static let judgedTokens = 16_000
    private static let judgedCalls = 10
    private static let named = 3
    private static let kept: TimeInterval = 300

    public init(root: URL = defaultDataRoot(), cacheTTL: TimeInterval = 60) {
        self.root = root
        self.cache = DoctorScanCache(ttl: cacheTTL)
    }

    private struct Call {
        let route: String
        let at: Date
        let sent: Int
        let read: Int?
        let parted: String?
    }

    private struct Tally {
        var calls = 0
        var judged = 0
        var unread = 0
        var sent = 0
        var fresh = 0
        var again = 0
        var parted: [String: Int] = [:]

        mutating func add(_ other: Tally) {
            calls += other.calls
            judged += other.judged
            unread += other.unread
            sent += other.sent
            fresh += other.fresh
            again += other.again
            parted.merge(other.parted, uniquingKeysWith: +)
        }
    }

    public func run(fresh: Bool) async -> CheckResult {
        await cache.read(fresh: fresh) { await measure(now: $0) }
    }

    private func measure(now moment: Date) async -> CheckResult {
        guard let window = DoctorWindowFloor.resolve(root: root, now: moment) else {
            return DoctorWindowFloor.unread(root: root, id: id, title: title)
        }
        var conversations: [String: [Call]] = [:]
        let summary: TurnTraceScanSummary
        do {
            summary = try await TurnTraceWindowReader.scan(root: root, now: moment, floor: window.floor, kinds: ["llm.call"]) { row in
                guard let session = row.sessionId, let call = Self.call(row) else { return }
                conversations[session, default: []].append(call)
            }
        } catch {
            return CheckResult(source: TurnTraceWindowReader.source, id: id, title: title, status: "fail",
                detail: "The experience record could not be read, so prompt reuse is unmeasured \(window.describedAs): \(error).",
                harm: "Prompt reuse problems cannot be diagnosed from the saved turns.")
        }
        let tallies = conversations.mapValues(Self.tally)
        let whole = tallies.values.reduce(into: Tally()) { $0.add($1) }
        guard whole.judged > 0 else {
            return CheckResult(source: TurnTraceWindowReader.source, id: id, title: title, status: summary.standing("unmeasured"),
                detail: "UNMEASURED \(window.describedAs): no call followed another in its conversation while the provider still kept it"
                    + summary.coverageDetail + ".", human_action: summary.recovery)
        }
        let costly = tallies.sorted { ($0.value.fresh, $0.key) > ($1.value.fresh, $1.key) }.prefix(Self.named)
        var parts = [
            "\(window.describedAs): \(whole.calls) call(s) in \(tallies.count) conversation(s) sent \(whole.sent) input tokens,"
                + " \(whole.sent - whole.fresh) of them read from cache"
                + (whole.unread > 0 ? " (\(whole.unread) call(s) told no cache reading and are not in those tokens)" : ""),
            "\(whole.again) tokens were paid again in \(whole.parted.values.reduce(0, +)) of \(whole.judged) call(s) that followed another"
                + " in time and read under half of what both sent" + Self.causes(whole.parted),
            "most tokens not read from cache: " + costly.map { "\($0.key) \($0.value.fresh) in \($0.value.calls) call(s)" }.joined(separator: ", "),
            summary.windowCovered,
        ]
        parts.append(contentsOf: summary.coverageParts)
        let wasteful = whole.judged >= Self.judgedCalls && whole.again * 4 > whole.fresh
        return CheckResult(source: TurnTraceWindowReader.source, id: id, title: title, status: summary.standing(wasteful ? "warn" : "ok"),
            detail: parts.joined(separator: "; ") + ".",
            harm: wasteful ? "Repeated prompt processing uses extra provider time and tokens." : nil,
            human_action: wasteful ? """
                Read firstDifference on the llm.call rows of the conversations named here: it says where a request parted from the one before. \
                Fit the request to that provider's cache rule there.
                """ : summary.recovery,
            owner: wasteful ? .builder : nil)
    }

    private static func call(_ row: TurnTraceEvent) -> Call? {
        guard let payload = row.payload.objectValue, payload["status"] == .string("ok"),
              payload["purpose"] == .string("turn") || payload["purpose"] == .string("tool_round"),
              let provider = payload["provider"]?.stringValue else { return nil }
        let usage = LLMUsage(
            inputTokens: payload["inputTokens"]?.intValue,
            cacheReadInputTokens: payload["cacheReadInputTokens"]?.intValue,
            cacheCreationInputTokens: payload["cacheCreationInputTokens"]?.intValue,
            additiveInputCounters: LLMUsage.persistedAdditiveInputCounters(payload["additiveInputCounters"], provider: provider)
        )
        guard let sent = usage.logicalInputTokens() else { return nil }
        return Call(route: provider + "/" + (payload["model"]?.stringValue ?? ""), at: row.ts, sent: sent, read: usage.cacheReadInputTokens,
                    parted: payload["firstDifference"]?.objectValue?["part"]?.stringValue)
    }

    private static func tally(_ calls: [Call]) -> Tally {
        var tally = Tally(), before: [String: Call] = [:]
        for call in calls.sorted(by: { $0.at < $1.at }) {
            tally.calls += 1
            if let read = call.read {
                tally.sent += call.sent
                tally.fresh += max(0, call.sent - read)
            } else { tally.unread += 1 }
            if let last = before.updateValue(call, forKey: call.route), let read = call.read, call.at.timeIntervalSince(last.at) <= kept {
                let shared = min(last.sent, call.sent)
                if shared >= judgedTokens {
                    tally.judged += 1
                    if read * 2 < shared {
                        tally.again += shared - read
                        tally.parted[call.parted ?? "unrecorded", default: 0] += 1
                    }
                }
            }
        }
        return tally
    }

    private static func causes(_ parted: [String: Int]) -> String {
        guard !parted.isEmpty else { return "" }
        return " (parted at " + parted.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ")"
    }
}
