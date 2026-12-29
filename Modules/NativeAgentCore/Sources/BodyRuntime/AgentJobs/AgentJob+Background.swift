import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJob+Background.swift` | Work still owed after a turn, keyed by the other program's task identities, and the standing of a watch that lost sight of it. |

extension AgentJob {
    struct Background: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case helper, command, task }
        var pending: [String: Kind] = [:]
        var helperCommands: [String: Set<String>]?
        var reportingTurns: [String: String]?
        var turnEndedAt: Date?
        var awaitingReport = false
        var told: String?
        var findings: [String: Finding]?

        struct Finding: Codable, Sendable, Equatable {
            let failed: Bool
            let exitCode: Int?
            var report: Report
            var short: String?
            var thread: String?
            var name: String?
            var outcome: String?
            var kind: Kind?
            var isCommand: Bool { thread == nil && (kind ?? .command) == .command }
            var ending: String? {
                if failed, outcome == nil || outcome == "completed" { return "failed" }
                return outcome
            }

            init(thread: String, name: String?, outcome: String, text: String?) {
                self.thread = thread
                self.name = name.flatMap { try? ProviderToolResultPage.redactedText($0) }
                self.outcome = outcome
                failed = outcome != "completed"
                exitCode = nil
                let words = text.map { (try? ProviderToolResultPage.redactedText($0)) ?? "[report unreadable]" } ?? ""
                report = .init(text: words, truncated: false, model: nil, partial: failed ? true : nil)
                if words.count > 600 { short = String(words.prefix(600)) + "…" }
            }

            init(id: String, command: String?, status: String, exit: Int?, output: String?) {
                failed = (exit.map { $0 != 0 } ?? false) || ["failed", "killed", "stopped", "cancelled", "declined"].contains(status)
                exitCode = exit
                outcome = status
                let state = status + (exit.map { ", exit \($0)" } ?? "")
                let title = (try? ProviderToolResultPage.redactedText(command ?? id)) ?? "[command unreadable]"
                let text = output.map { (try? ProviderToolResultPage.redactedText($0)) ?? "[output unreadable]" }
                let words = state + " · " + title + (text.map { "\n" + $0 } ?? "")
                report = .init(text: words, truncated: false, model: nil)
                if title.count > 240 || (text?.count ?? 0) > 600 {
                    let line = String(title.prefix(240)) + (title.count > 240 ? "…" : "")
                    let end = text.map { "\n" + ($0.count > 600 ? "…" : "") + String($0.suffix(600)) } ?? ""
                    short = state + " · " + line + end
                }
            }
        }

        var results: [(key: String, value: Finding)] {
            (findings ?? [:]).sorted { a, b in
                a.value.failed == b.value.failed ? a.key < b.key : a.value.failed
            }
        }

        var news: [Finding] { results.map(\.value).filter { $0.thread == nil && ($0.failed || told != nil) } }

        var helperSummary: String? {
            guard let findings else { return nil }
            let helpers = findings.values.filter { $0.thread != nil }
            guard !helpers.isEmpty else { return nil }
            let failed = helpers.filter(\.failed).count
            return "\(helpers.count) Codex helper\(helpers.count == 1 ? "" : "s"), \(failed) failed."
        }

        mutating func finished(_ id: String, kind: Kind, command: String?, status: String, fields: [String: JSONValue], output: String?) {
            let exit = fields["exitCode"] ?? fields["exit_code"]
            let code = exit?.exactIntegerValue ?? exit?.stringValue.flatMap { Int($0) }
            let streams = [fields["stdout"]?.stringValue ?? output, fields["stderr"]?.stringValue].compactMap { $0 }
            let words = streams.isEmpty ? nil : streams.joined(separator: "\n")
            var found = Finding(id: id, command: command ?? fields["command"]?.nonblankString, status: status,
                                exit: code, output: words)
            found.kind = kind
            if findings == nil { findings = [:] }
            findings?[id] = found
        }

        private mutating func keepReports(_ id: String, store: AgentJobStore, prior: Background?) throws {
            for (key, var found) in findings ?? [:] {
                guard let short = found.short else { continue }
                let full = found.report.text
                if let saved = prior?.findings?[key], saved.report.whole == SHA256Hex.of(utf8: full) {
                    found.report.whole = saved.report.whole
                } else { found.report.whole = try store.saveReport(full, for: id) }
                found.report.text = short
                found.report.truncated = true
                found.short = nil
                findings?[key] = found
            }
        }

        var outstanding: Bool { !pending.isEmpty || awaitingReport }
        var onlyCommands: Bool { !pending.isEmpty && !pending.values.contains(.helper) }

        mutating func over() {
            pending = [:]
            helperCommands = nil
            awaitingReport = false
        }

        var words: String {
            let count = pending.count
            guard count > 0 else { return "Waiting for their report" }
            let kind = Set(pending.values)
            if kind == [.helper] { return count == 1 ? "Their helper is still working" : "Their \(count) helpers are still working" }
            let what = kind == [.command] ? "background command" : "background task"
            return count == 1 ? "Their \(what) is still running" : "Their \(count) \(what)s are still running"
        }

        mutating func reporting(_ id: String, in session: String) {
            if reportingTurns == nil { reportingTurns = [:] }
            reportingTurns?[session] = id
        }

        mutating func turnEnded() {
            if turnEndedAt == nil { turnEndedAt = Date() }
        }

        func record(_ id: String, attempt: String, store: AgentJobStore) throws {
            try store.update(id) { job in
                guard !job.state.isTerminal, job.attempt?.id == attempt, job.ending == nil else { return }
                var work = self
                try work.keepReports(id, store: store, prior: job.attempt?.background)
                if let at = job.attempt?.background?.turnEndedAt { work.turnEndedAt = at }
                work.told = job.attempt?.background?.told
                if job.attempt?.sight != nil, job.state == .working { job.returnOwed = nil }
                job.attempt?.background = work
                job.attempt?.sight = nil
            }
        }
    }

    var helperSummary: String? {
        guard let summary = attempt?.background?.helperSummary else { return nil }
        return report?.text.trimmedNonEmpty == nil ? "No lead answer recorded. " + summary : summary
    }

    var turnSaid: Bool {
        state == .working && attempt?.sight == nil && attempt?.ending == nil && attempt?.background?.told != nil
    }

    var following: String? {
        guard state == .working, !isChecking, let attempt, attempt.ending == nil else { return nil }
        if let sight = attempt.sight {
            let when = NativeTimestampFormat.local(sight.seen ?? attempt.sent ?? startedAt)
            let last = attempt.background?.outstanding == true ? "Work was still outstanding" : dispatchEvidence
            return (last.map { $0 + ". " } ?? "") + "No confirmation since \(when), \(sight.why.words)"
        }
        if let work = attempt.background, work.outstanding { return work.words }
        return nil
    }
}

extension AgentJobs {
    static func gap(_ id: String, root: URL, why: AgentJob.Sight.Why, seen: Date? = nil) async throws {
        guard !Task.isCancelled, await !AgentJobFlights.shared.isLeaving(root) else { return }
        let store = AgentJobStore(dataRoot: root)
        var lost = false, notify = false
        let job = try store.update(id) { job in
            guard !job.state.isTerminal, job.ending == nil, job.attempt?.stop == nil, !job.awaitingRelayReport else { return }
            if job.attempt?.sight == nil {
                job.attempt?.sight = .init(why: why, seen: seen ?? job.updatedAt)
                lost = true
            }
            guard job.state == .working, job.attempt?.sightTold != true else { return }
            job.attempt?.sightTold = true
            job.returnOwed = true
            notify = true
        }
        if lost || notify { await AgentJobFlights.shared.changed(id, dataRoot: root, change: .gap(id)) }
        guard notify else { return }
        await NativeAgentCore.settle { await bring(job, store: store, dataRoot: root) }
    }

    static func turnSaid(_ words: String?, model: String? = nil, job id: String, attempt: String, root: URL) async throws {
        guard let words = try words?.trimmedNonEmpty.map(ProviderToolResultPage.redactedText) else { return }
        let store = AgentJobStore(dataRoot: root), said = SHA256Hex.of(utf8: words)
        guard let held = try store.job(id).attempt, held.id == attempt, held.background?.onlyCommands == true,
              held.background?.told == nil else { return }
        let whole = words.count > reportLimit ? try store.saveReport(words, for: id) : nil
        var fresh = false
        let job = try store.update(id) { job in
            guard job.state == .working, job.attempt?.id == attempt, job.ending == nil, job.attempt?.stop == nil,
                  job.attempt?.relay?.reported == nil, job.attempt?.background?.onlyCommands == true else { return }
            let shaped = job.result.map { answer(words, shape: $0) }
            job.report = .init(text: String(words.prefix(reportLimit)), truncated: words.count > reportLimit, model: model, whole: whole,
                               value: shaped?.value, valueError: shaped?.problem, valueInReport: shaped?.inReport == true ? true : nil,
                               partial: true)
            job.attempt?.background?.told = said
            job.attempt?.sight = nil
            job.returnOwed = true
            fresh = true
        }
        guard fresh else { return }
        await AgentJobFlights.shared.changed(id, dataRoot: root)
        await NativeAgentCore.settle { await bring(job, store: store, dataRoot: root) }
    }

    struct RecordWatch: Sendable {
        private let watcher: FileChangeWatcher
        let events: AsyncStream<Void>
        private let signal: AsyncStream<Void>.Continuation

        typealias Events = (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation)

        init(_ paths: [URL], pair: Events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))) throws {
            watcher = FileChangeWatcher(paths: paths, observing: nil, noFollow: true, onFailure: { _ in
                pair.continuation.finish()
            }, observed: { _, _ in pair.continuation.yield() })
            events = pair.stream
            signal = pair.continuation
            guard watcher.isArmed else { watcher.cancel(); throw LostSight(why: .unreadable) }
        }

        func cancel() { watcher.cancel(); signal.finish() }
    }
}
