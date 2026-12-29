import SenseCore
import Foundation
import Darwin
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `AgentJobs+Settlement.swift` | Settle runner events and live sends: the attempt's ending is saved first, then its files, check and return, each kept as it is made so settling again finds them. |

extension AgentJobs {
    struct SendEnding: Sendable {
        var outcome: JobOutcome
        var answer: String?
        var model: String?
        var partial = false
        var seen: Date?
        var called: String?
        var calledAt: Date?
        var changed: SessionExchange.Changed?
        var recovered: (attempt: String, work: AgentJob.Background)?

        init(_ outcome: JobOutcome, answer: String? = nil, called: String? = nil, changed: SessionExchange.Changed? = nil) {
            self.outcome = outcome
            self.answer = answer
            self.changed = changed
            self.called = called
            partial = outcome != .finished
        }

        static func lost(_ why: AgentJob.Sight.Why?, said: String?, seen: Date?, _ detail: String? = nil) -> SendEnding {
            var ending = SendEnding(.unknown(detail ?? why.map(lostSight) ?? "Nothing is watching it now, so how it ended is unknown. Nothing was resent.",
                lost: why), answer: said)
            ending.seen = seen
            return ending
        }

        static func lost(to error: any Error, said: String?, seen: Date?) -> SendEnding {
            let why: AgentJob.Sight.Why? = error is CancellationError || Task.isCancelled ? nil : (error as? LostSight)?.why ?? .unreadable
            return lost(why, said: said, seen: seen)
        }
    }

    static let uncertainStart = "The job may have started. Its outcome is unknown. Nothing was resent."

    static func lostSight(_ why: AgentJob.Sight.Why) -> String {
        "How it ended is unknown: \(why.words). Nothing was resent."
    }

    @discardableResult
    static func watchSend(_ job: AgentJob, root: URL, replacing: (@Sendable () throws -> Void)? = nil,
                          close: @escaping @Sendable () async -> Void,
                          observe: @escaping @Sendable () async throws -> SendEnding) async -> String? {
        let id = job.id
        do {
            let started = try await AgentJobFlights.shared.watch(id, dataRoot: root, replacing: replacing) {
                let ending: SendEnding
                do {
                    let current = try AgentJobStore(dataRoot: root).job(id)
                    guard replacing != nil || current.send == job.send,
                          !current.state.isTerminal || current.attempt?.relay?.reported != nil else { return await close() }
                    ending = try await observe()
                } catch { ending = .lost(to: error, said: nil, seen: nil) }
                await close()
                if Task.isCancelled, case .unknown = ending.outcome,
                   let current = try? AgentJobStore(dataRoot: root).job(id), current.attempt?.stop == nil { return }
                if case .claude? = job.send, let latest = try? AgentJobStore(dataRoot: root).job(id),
                   latest.transcriptRelay != job.transcriptRelay { return }
                await endSend(id, root: root, ending)
            }
            if started { return nil }
            await close()
            return "Another watch is active."
        } catch {
            await close()
            return error.localizedDescription
        }
    }

    static func endSend(_ id: String, root: URL, _ ending: SendEnding, told: Bool = false) async {
        await NativeAgentCore.settle {
            let store = AgentJobStore(dataRoot: root)
            var report: AgentJob.Report?
            if let recovered = ending.recovered {
                do { try recovered.work.record(id, attempt: recovered.attempt, store: store) }
                catch { unkept(id, "keep recovered background results", error) }
            }
            if let answer = ending.answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                do {
                    let text = try ProviderToolResultPage.redactedText(answer)
                    report = liveReport(text)
                    if report?.truncated == true { report?.whole = try store.saveReport(text, for: id) }
                } catch {
                    unkept(id, "keep the redacted live answer", error)
                    if report == nil { report = .init(text: "", truncated: true, model: nil) }
                }
                if ending.partial { report?.partial = true }
            }
            await settle(id, ending.outcome, report: report, seen: ending.seen, changed: ending.changed, transcript: true, told: told, store: store, dataRoot: root,
                         register: AppToolExecutor.jobRegistrar(dataRoot: root))
        }
    }

    @discardableResult
    static func claimSend(_ job: AgentJob, after: String?, root: URL) throws -> AgentJob {
        guard let attempt = job.attempt else { throw JobHalted() }
        return try AgentJobStore(dataRoot: root).claim(job.id, attempt, after: after, session: nil, interrupted: false)
    }

    static func unstartedSend(_ job: AgentJob, root: URL, refused: Bool) async {
        if refused {
            let store = AgentJobStore(dataRoot: root)
            do { try store.withdraw(job.id) }
            catch { unkept(job.id, "withdraw a refused send", error) }
        } else {
            await watchSend(job, root: root, close: {}) {
                try await observe(job, watching: true, dataRoot: root)
            }
        }
    }

    static func recordPickup(_ id: String, root: URL, expected: String, review: AgentJob.CodexQueue.Review) async throws {
        let store = AgentJobStore(dataRoot: root)
        let job = try store.update(id) { job in
            guard job.state == .working, job.codexTurn == nil, job.codexQueue?.id == expected,
                  try DataRootLife.isCurrent(job.lifeID, in: root) else { return }
            job.codexQueue?.review = review
            job.returnOwed = review == .pending ? true : nil
        }
        guard job.pickupOverdue, job.returnOwed == true else { return }
        await NativeAgentCore.settle { await bring(job, store: store, dataRoot: root) }
    }

    static func liveProgress(_ id: String, root: URL, turn: String? = nil, arrived: Date? = nil, waiting: JobPermissionRequest?, stopUnconfirmed: Bool = false) async throws {
        let store = AgentJobStore(dataRoot: root)
        let job = try store.update(id) { job in
            guard !job.state.isTerminal, job.attempt?.relay?.asked == nil, job.attempt?.relay?.reported == nil else { return }
            if job.attempt?.sight != nil, job.state == .working { job.returnOwed = nil }
            job.attempt?.sight = nil
            if let turn {
                guard job.codexTurn == nil || job.codexTurn == turn else { throw JobDoorFailure("The matched Codex turn changed.") }
                if job.codexTurn == nil { job.returnOwed = nil }
                job.sawCodexTurn(turn, thread: job.session, at: arrived)
                job.codexStopUnconfirmed = stopUnconfirmed ? true : nil
            }
            if turn != nil || job.request != waiting { job.say(.note, waiting?.subject, theirs: true) }
            guard job.request != waiting else { return }
            let changed = job.request?.id != waiting?.id
            job.request = waiting
            job.state = waiting == nil ? .working : .needsYou
            if changed { job.returnOwed = waiting == nil ? nil : true }
        }
        if job.state == .needsYou { await announceQuestion(job, store: store, root: root) }
    }

    static func announceQuestion(_ job: AgentJob, store: AgentJobStore, root: URL) async {
        await AgentJobFlights.shared.changed(job.id, dataRoot: root)
        if job.returnOwed == true {
            await NativeAgentCore.settle { await bring(job, store: store, dataRoot: root) }
        }
    }

    static func consume(_ id: String, _ events: AsyncThrowingStream<JobEvent, Error>, told: Bool = false, dataRoot: URL,
                        register: @escaping AgentJobRegistrar) async {
        let store = AgentJobStore(dataRoot: dataRoot)
        var ended: (outcome: JobOutcome, theirs: Bool) = (.unknown("The job door closed without a terminal event.", lost: .gone), false)
        var unkept = false
        do {
            events: for try await event in events {
                switch event {
                case .accepted:
                    keep(id, store: store) { if !$0.isOwn, $0.attempt?.arrivedAt == nil { $0.received(at: Date(), answering: true) } }
                    follow(id, store: store, dataRoot: dataRoot)
                case .working(let note, let theirs):
                    keep(id, store: store) {
                        if $0.request == nil { $0.state = .working }
                        $0.say(.note, String(note.prefix(500)), theirs: theirs)
                    }
                case .stopUnconfirmed(let why):
                    keep(id, store: store) { $0.say(.note, String(why.prefix(500))) }
                    await AgentJobFlights.shared.unconfirmed(id, dataRoot: dataRoot)
                case .needsYou(let request): await asked(id, request, store: store, dataRoot: dataRoot)
                case .suspended(let request): return await asked(id, request, store: store, dataRoot: dataRoot)
                case .answered(let request):
                    keep(id, store: store) {
                        guard $0.request != nil, request == nil || $0.request?.id == request else { return }
                        $0.request = nil; $0.state = .working; $0.returnOwed = nil
                    }
                case .deliverable(let deliverable):
                    if !(await receive(id, deliverable, store: store, dataRoot: dataRoot, register: register)) { unkept = true }
                case .ended(let outcome, let theirs):
                    ended = (outcome, theirs)
                    break events
                }
            }
        } catch { ended.outcome = .unknown("\(error.localizedDescription). Nothing was resent.", lost: .gone) }
        await settle(id, ended.outcome, theirs: ended.theirs, unkept: unkept, told: told, store: store, dataRoot: dataRoot, register: register)
    }

    private static func asked(_ id: String, _ request: JobPermissionRequest, store: AgentJobStore, dataRoot: URL) async {
        let job: AgentJob
        do {
            job = try store.update(id) {
                guard !$0.state.isTerminal else { return }
                let fresh = $0.request?.id != request.id
                $0.state = .needsYou
                $0.request = request
                if fresh { $0.returnOwed = $0.asks == .agent ? true : nil }
            }
        } catch { return unkept(id, "keep its question", error) }
        if job.state == .needsYou { await announceQuestion(job, store: store, root: dataRoot) }
    }

    @discardableResult
    static func follow(_ id: String, store: AgentJobStore, dataRoot: URL) -> Bool {
        do {
            try store.acceptFollowed(by: id)?.judgments?.last?.record(root: dataRoot)
            return true
        } catch {
            unkept(id, "record the ending it continues", error)
            return false
        }
    }

    @discardableResult
    static func keep(_ id: String, store: AgentJobStore, deliverables: [AgentJob.Deliverable] = [],
                     _ change: (inout AgentJob) -> Void = { _ in }) -> AgentJob.State? {
        do {
            return try store.update(id) {
                let ended = $0.state.isTerminal
                let new = ended ? deliverables.filter { $0.ref != nil } : deliverables
                $0.deliverables.removeAll { kept in new.contains { $0.path == kept.path } }
                $0.deliverables += new
                if !ended { change(&$0) }
            }.state
        } catch {
            unkept(id, "keep an event", error)
            return nil
        }
    }

    static func receive(_ id: String, _ deliverable: JobDeliverable, store: AgentJobStore, dataRoot: URL, register: AgentJobRegistrar) async -> Bool {
        let job: AgentJob
        do { job = try store.job(id) } catch {
            unkept(id, "read before a deliverable", error)
            return false
        }
        guard !job.state.isTerminal else { return true }
        let folder = job.envelope.folder
        var provenance = job.provenance
        var rows: [AgentJob.Deliverable] = []
        for artifact in deliverable.artifacts {
            let file = artifact.standardizedFileURL.resolvingSymlinksInPath()
            guard let folder, file.path.hasPrefix(folder + "/") else {
                rows.append(.init(path: file.path, refusal: "outside the job's folder; only what it made in its folder is yours"))
                continue
            }
            if let kept = job.deliverables.first(where: { $0.path == file.path && $0.ref != nil }) {
                rows.append(kept)
                continue
            }
            do {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    rows.append(.init(path: file.path, refusal: "not a regular file"))
                    continue
                }
                let made = try await register(file, provenance)
                provenance.held.insert(made.ref)
                rows.append(.init(path: file.path, ref: made.ref, version: made.version))
            } catch { rows.append(.init(path: file.path, refusal: error.localizedDescription)) }
        }
        var kept = rows, whole: String?
        if let text = deliverable.report, text.count > reportLimit {
            do { whole = try store.saveReport(text, for: id) }
            catch { kept.append(.init(path: "the whole report", refusal: "it could not be saved: \(error.localizedDescription)")) }
        }
        let shaped = deliverable.partial ? nil : job.result.map { Self.answer(deliverable.report ?? "", shape: $0) }
        return keep(id, store: store, deliverables: kept) {
            if let text = deliverable.report, !deliverable.partial || $0.attempt?.background?.told == nil {
                $0.report = .init(text: String(text.prefix(reportLimit)), truncated: text.count > reportLimit,
                                  model: deliverable.model, sources: job.isOwn ? deliverable.sources : nil, whole: whole,
                                  value: shaped?.value, valueError: shaped?.problem, valueInReport: shaped?.inReport == true ? true : nil,
                                  partial: deliverable.partial ? true : nil)
                if let model = deliverable.model { $0.attempt?.ran?.model = model }
            }
        } != nil
    }

    static func settle(_ id: String, _ outcome: JobOutcome, theirs: Bool = false, unkept: Bool = false,
                       report: AgentJob.Report? = nil, seen: Date? = nil, changed: SessionExchange.Changed? = nil, transcript: Bool = false, told: Bool = false, store: AgentJobStore, dataRoot: URL,
                       register: AgentJobRegistrar) async {
        let flights = AgentJobFlights.shared
        var job: AgentJob
        do { job = try store.end(id, outcome, theirs: theirs, unkept: unkept, report: report, seen: seen, changed: changed, transcript: transcript) }
        catch { return Self.unkept(id, "save its ending", error) }
        guard !job.state.isTerminal, !(job.awaitingRelayReport && job.ending == nil) else { return }
        let ending: JobOutcome
        switch (outcome, job.ending) {
        case (.interrupted(let why), .interrupted?):
            keep(id, store: store) { $0.say(.detail, String(why.prefix(500))) }
            return
        case (_, nil), (_, .interrupted?):
            if await flights.isLeaving(dataRoot) { return }
            if case .unknown(_, let lost) = outcome, !job.isOwn, job.attempt?.sent != nil, job.attempt?.stop == nil {
                do { try await gap(id, root: dataRoot, why: lost ?? .unreadable, seen: seen) }
                catch { Self.unkept(id, "keep its last sight", error) }
                return
            }
            ending = outcome
        case (_, let saved?): ending = saved
        }
        var kept = job.attempt?.unkept != true
        if ending == .finished {
            follow(id, store: store, dataRoot: dataRoot)
            if let worktree = job.worktree, worktree.files == nil {
                let diff = await capture(job, worktree, dataRoot: dataRoot, register: register)
                do {
                    job = try store.update(id) {
                        $0.worktree = diff.worktree
                        guard let row = diff.deliverable else { return }
                        $0.deliverables.removeAll { $0.path == row.path }
                        $0.deliverables.append(row)
                    }
                } catch {
                    Self.unkept(id, "keep its diff", error)
                    kept = false
                }
            }
            if kept, job.check == nil, job.done != nil, !job.deliverables.contains(where: { $0.refusal != nil }) {
                do {
                    guard let next = try await checked(job, store: store, dataRoot: dataRoot) else { return }
                    job = next
                } catch { return Self.unkept(id, "keep its check", error) }
            }
        }
        let remains: AgentJob.Left? = if ending == .finished { nil } else { await left(by: job) }
        let asked: Bool = switch ending {
        case .finished where job.attempt?.stop != nil && job.attempt?.background?.told != nil, .stopped, .unknown:
            await flights.isStopping(id, dataRoot: dataRoot) && job.attempt?.stopBy != .user
        default: false
        }
        let ended: AgentJob?
        do { ended = try store.finish(id, told: told || asked) { $0.left = remains; close(&$0, ending, kept: kept) } }
        catch { return Self.unkept(id, "record its end", error) }
        await flights.changed(id, dataRoot: dataRoot)
        guard let ended else { return }
        await NativeAgentCore.settle {
            await bring(ended, store: store, dataRoot: dataRoot)
            if !ended.isOwn { await HeldSends(dataRoot: dataRoot).reviewSilence(contact: ended.agent) }
        }
    }

    private static func close(_ job: inout AgentJob, _ ending: JobOutcome, kept: Bool) {
        if job.awaitingRelayReport, job.ending == nil { return }
        let theirs = job.attempt?.ending?.theirs == true
        let asked = job.attempt?.stop != nil
        if case .unknown = ending {} else { job.request = nil }
        if job.send != nil { job.say(.note, nil) }
        switch ending {
        case .finished where !kept:
            job.state = .failed
            job.say(.detail, "A returned deliverable could not be recorded.")
        case .finished:
            let refused = job.deliverables.compactMap { row in row.refusal.map { "\(row.path): \($0)" } }
            if !refused.isEmpty {
                job.state = .failed
                return job.say(.detail, "Returned artifacts could not be registered: " + refused.joined(separator: "; "))
            }
            switch job.check?.verdict {
            case .passed?: job.state = .done
            case .failed?, .unavailable?: job.state = .failed
            case .unchanged?, .unfinished?, .cutOff?, nil: job.state = .delivered
            }
            job.say(.detail, job.ended)
        case .failed(let why):
            job.state = .failed
            job.say(.detail, job.send == nil ? "Its door reported a failure: " + why
                : job.dispatchEvidence.map { $0 + ". " + why } ?? why, theirs: theirs)
        case .unknown where asked && !job.isOwn:
            job.request = nil
            job.state = .stopped
            job.say(.detail, TodayWords.capitalizedFirst(job.stopAsker) + " stopped following this job. Its work may continue there.")
        case .unknown(let why, _):
            job.state = .failed
            job.say(.detail, (asked ? TodayWords.capitalizedFirst(job.stopAsker) + " asked it to stop, and whether it stopped is not confirmed. " : "")
                + (job.dispatchEvidence.map { $0 + ". " + why } ?? why))
        case .notSent(let why):
            job.state = .failed
            job.follows = nil
            job.say(.detail, "Nothing was sent: " + why)
        case .stopped(let why), .interrupted(let why):
            job.state = .stopped
            job.say(.detail, "Stopped: " + why, theirs: theirs)
        }
    }

    static func unkept(_ id: String, _ stage: String, _ error: Error) {
        ModuleLog.app("[agent jobs] %@ could not %@: %@", id, stage, error.localizedDescription)
    }
}
