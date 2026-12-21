import SenseCore
import Foundation
import Darwin
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `AgentJobs+Settlement.swift` | Settle runner events and live sends, verify deliverables and return pickup notices, decision requests and exact endings. |

extension AgentJobs {
    typealias SendEnding = (outcome: JobOutcome, answer: String?)

    static let uncertainStart = "The job may have started. Its outcome is unknown. Nothing was resent."
    private static let lostSight = "The outcome is unknown because sight was lost before it could be confirmed. Nothing was resent."

    static func watchSend(_ id: String, root: URL, close: @escaping @Sendable () async -> Void,
                          observe: @escaping @Sendable () async throws -> SendEnding?) async {
        let store = AgentJobStore(dataRoot: root)
        await AgentJobFlights.shared.fly(id, dataRoot: root, runner: nil) {
            let ending: SendEnding?
            do {
                guard try !store.job(id).state.isTerminal else { return await close() }
                ending = try await observe()
            } catch {
                ending = nil
            }
            await close()
            if ending == nil, Task.isCancelled { return }
            await endSend(id, root: root, outcome: ending?.outcome ?? .failed(lostSight), answer: ending?.answer)
        }
    }

    static func endSend(_ id: String, root: URL, outcome: JobOutcome, answer: String? = nil) async {
        await NativeAgentCore.settle {
            let store = AgentJobStore(dataRoot: root)
            var report: AgentJob.Report?
            if let answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                do {
                    let text = try ProviderToolResultPage.redactedText(answer)
                    let cut = text.count > reportLimit
                    report = .init(text: String(text.prefix(reportLimit)), truncated: cut, model: nil)
                    if cut { report?.whole = try store.saveReport(text, for: id) }
                } catch {
                    owe(id, "keep the redacted live answer", error, store: store, dataRoot: root)
                    if report == nil { report = .init(text: "", truncated: true, model: nil) }
                }
            }
            await settle(id, outcome, store: store, dataRoot: root, register: AppToolExecutor.jobRegistrar(dataRoot: root),
                         report: report)
        }
    }

    static func unstartedSend(_ job: AgentJob, root: URL, refused: Bool) async {
        if refused {
            let store = AgentJobStore(dataRoot: root)
            do { try store.withdraw(job.id) }
            catch { owe(job.id, "withdraw a refused send", error, store: store, dataRoot: root) }
        } else {
            await endSend(job.id, root: root, outcome: .failed("Delivery was not confirmed. The outcome is unknown. Nothing was resent."))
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
        await NativeAgentCore.settle { await wake(job, store: store, dataRoot: root) }
    }

    static func liveProgress(_ id: String, root: URL, turn: String? = nil, waiting: JobPermissionRequest?, stopUnconfirmed: Bool = false) async throws {
        let store = AgentJobStore(dataRoot: root)
        let job = try store.update(id) { job in
            guard job.send != nil, !job.state.isTerminal else { return }
            if let turn {
                guard job.codexTurn == nil || job.codexTurn == turn else { throw JobDoorFailure("The matched Codex turn changed.") }
                if job.codexTurn == nil { job.returnOwed = nil }
                job.codexTurn = turn
                job.codexStopUnconfirmed = stopUnconfirmed ? true : nil
            }
            if turn != nil || job.request != waiting { job.note = waiting?.subject }
            guard job.request != waiting else { return }
            let changed = job.request?.id != waiting?.id
            job.request = waiting
            job.state = waiting == nil ? .working : .needsYou
            if changed { job.returnOwed = waiting == nil ? nil : true }
        }
        if job.state == .needsYou, job.returnOwed == true {
            await NativeAgentCore.settle { await wake(job, store: store, dataRoot: root) }
        }
    }

    static func consume(_ id: String, _ events: AsyncThrowingStream<JobEvent, Error>, dataRoot: URL, runner: (any JobRunner)? = nil,
                        register: @escaping AgentJobRegistrar) async {
        let store = AgentJobStore(dataRoot: dataRoot)
        var outcome: JobOutcome?
        var terminalSession: String?
        var receiptFailed = false
        do {
            for try await event in events {
                switch event {
                case .started(let session):
                    if runner == nil { keep(id, store: store, dataRoot: dataRoot) { $0.session = session } }
                    do {
                        if try store.job(id).stoppedByHer == true {
                            if let runner {
                                do { try await runner.cancel(session: session) }
                                catch { owe(id, "stop a job that was stopped while it started", error, store: store, dataRoot: dataRoot) }
                                return
                            }
                            await AgentJobFlights.shared.take(id, dataRoot: dataRoot)?.task.cancel()
                        }
                    } catch { owe(id, "read a job as it started", error, store: store, dataRoot: dataRoot) }
                case .working(let note):
                    keep(id, store: store, dataRoot: dataRoot) { $0.state = .working; $0.request = nil; $0.note = String(note.prefix(500)) }
                case .needsYou(let request): keep(id, store: store, dataRoot: dataRoot) { $0.state = .needsYou; $0.request = request }
                case .deliverable(let deliverable):
                    if !receive(id, deliverable, store: store, dataRoot: dataRoot, register: register) { receiptFailed = true }
                case .ended(let ended, let session): outcome = ended; terminalSession = session
                case .interrupted(let why):
                    keep(id, store: store, dataRoot: dataRoot) { $0.detail = String(why.prefix(500)) }
                    return
                }
                if outcome != nil { break }
            }
        } catch is CancellationError {
        } catch { outcome = .failed("\(error.localizedDescription). Its organ's outcome is unknown; nothing was resent.") }
        guard !Task.isCancelled else { return }
        await settle(id, outcome ?? .failed("The job door closed without a terminal event; its outcome is unknown."), store: store, dataRoot: dataRoot,
                     register: register, receiptFailed: receiptFailed, terminalSession: terminalSession)
    }

    @discardableResult
    static func keep(_ id: String, store: AgentJobStore, dataRoot: URL, deliverables: [AgentJob.Deliverable] = [],
                     _ change: (inout AgentJob) -> Void = { _ in }) -> AgentJob.State? {
        do {
            return try store.update(id) {
                if $0.state.isTerminal {
                    $0.deliverables += deliverables.filter { $0.ref != nil }
                    return
                }
                $0.deliverables += deliverables
                change(&$0)
            }.state
        } catch {
            owe(id, "keep an event", error, store: store, dataRoot: dataRoot)
            return nil
        }
    }

    static func receive(_ id: String, _ deliverable: JobDeliverable, store: AgentJobStore, dataRoot: URL, register: AgentJobRegistrar) -> Bool {
        let job: AgentJob
        do { job = try store.job(id) } catch {
            owe(id, "read before a deliverable", error, store: store, dataRoot: dataRoot)
            return false
        }
        guard !job.state.isTerminal else { return true }
        let folder = job.envelope.folder
        let provenance = job.provenance
        let rows = deliverable.artifacts.map { artifact -> AgentJob.Deliverable in
            let file = artifact.standardizedFileURL.resolvingSymlinksInPath()
            guard let folder, file.path.hasPrefix(folder + "/") else {
                return .init(path: file.path, refusal: "outside the job's folder; only what it made in its folder is yours")
            }
            do {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    return .init(path: file.path, refusal: "not a regular file")
                }
                let made = try register(file, provenance)
                return .init(path: file.path, ref: made.ref, version: made.version)
            } catch { return .init(path: file.path, refusal: error.localizedDescription) }
        }
        var kept = rows, whole: String?
        if let text = deliverable.report, text.count > reportLimit {
            do { whole = try store.saveReport(text, for: id) }
            catch { kept.append(.init(path: "the whole report", refusal: "it could not be saved: \(error.localizedDescription)")) }
        }
        let shaped = job.result.map { Self.answer(deliverable.report ?? "", shape: $0) }
        return keep(id, store: store, dataRoot: dataRoot, deliverables: kept) {
            if let text = deliverable.report {
                $0.report = .init(text: String(text.prefix(reportLimit)), truncated: text.count > reportLimit,
                                  model: deliverable.model, sources: job.isOwn ? deliverable.sources : nil, whole: whole,
                                  value: shaped?.value, valueError: shaped?.problem)
            }
        } != nil
    }

    static func settle(_ id: String, _ outcome: JobOutcome, store: AgentJobStore, dataRoot: URL,
                       register: AgentJobRegistrar, receiptFailed: Bool = false, terminalSession: String? = nil,
                       report: AgentJob.Report? = nil) async {
        var job: AgentJob
        do { job = try store.job(id) } catch { return owe(id, "read at its end", error, store: store, dataRoot: dataRoot) }
        guard !job.state.isTerminal else { return }
        var receiptFailed = receiptFailed
        var captured: (worktree: AgentJob.Worktree, deliverable: AgentJob.Deliverable?)?
        if outcome == .finished, let worktree = job.worktree {
            let diff = await capture(job, worktree, dataRoot: dataRoot, register: register)
            captured = diff
            if let row = diff.deliverable, row.ref != nil {
                let state = await NativeAgentCore.settle {
                    keep(id, store: store, dataRoot: dataRoot, deliverables: [row])
                }
                if state?.isTerminal == true { return }
                if state == nil {
                    receiptFailed = true
                    captured = nil
                }
            }
            job.worktree = diff.worktree
        }
        let terminalCheck: AgentJob.Check?
        if outcome == .finished, !receiptFailed, captured?.deliverable?.refusal == nil, !job.deliverables.contains(where: { $0.refusal != nil }) {
            guard !Task.isCancelled else { return }
            terminalCheck = await check(job)
        } else {
            terminalCheck = nil
        }
        let ended: AgentJob?
        do {
            ended = try store.finish(id) {
                if let terminalSession { $0.session = terminalSession }
                if let report { $0.report = report }
                if let captured {
                    $0.worktree = captured.worktree
                    if let row = captured.deliverable, row.ref == nil { $0.deliverables.append(row) }
                }
                $0.check = terminalCheck
                $0.request = nil
                if $0.send != nil { $0.note = nil }
                switch outcome {
                case .finished where receiptFailed:
                    $0.state = .failed
                    $0.detail = "A returned deliverable could not be recorded."
                case .finished:
                    let refused = $0.deliverables.compactMap { row in row.refusal.map { "\(row.path): \($0)" } }
                    if !refused.isEmpty {
                        $0.state = .failed
                        $0.detail = "Returned artifacts could not be registered: " + refused.joined(separator: "; ")
                        break
                    }
                    switch $0.check?.verdict {
                    case .passed?: $0.state = .done; $0.detail = "Done: your check passed."
                    case .failed?: $0.state = .failed; $0.detail = "Your check did not pass; its output is under check."
                    case .unavailable?: $0.state = .failed; $0.detail = "Your required check could not run; its cause is under check."
                    case .unchanged?:
                        $0.state = .delivered
                        $0.detail = "Delivered, unchecked: the file your check names was already there and has not been modified since this job began."
                    case nil:
                        $0.state = .delivered
                        if $0.send == nil { $0.detail = "Delivered, unchecked: no check was set." }
                        else if $0.report == nil { $0.detail = "Turn completed without a recorded final answer." }
                        else if $0.report?.text.isEmpty == true { $0.detail = "Turn completed. Its answer could not be kept." }
                        else { $0.detail = "Turn completed with an answer." }
                    }
                case .failed(let why):
                    $0.state = .failed
                    if $0.send == nil { $0.detail = "Its door reported a failure: " + why }
                    else if let evidence = $0.dispatchEvidence { $0.detail = evidence + ". " + why }
                    else { $0.detail = why }
                case .stopped(let why):
                    $0.state = .stopped
                    if !$0.isOwn { $0.stoppedByHer = false }
                    $0.detail = "Stopped: " + why
                }
            }
        } catch { return owe(id, "record its end", error, store: store, dataRoot: dataRoot) }
        guard let ended else { return }
        await NativeAgentCore.settle {
            await wake(ended, store: store, dataRoot: dataRoot)
            if !ended.isOwn { await HeldSends(dataRoot: dataRoot).reviewSilence(contact: ended.agent) }
        }
    }

    static func wake(_ job: AgentJob, store: AgentJobStore, dataRoot: URL) async {
        let recorded: Happening?
        do { recorded = try await ExperienceStore.at(dataRoot).experience(Happening.id(once: job.returnOnce))?.happening }
        catch {
            ModuleLog.app("[agent jobs] Return of %@ waits: its recorded return could not be read: %@", job.id, error.localizedDescription)
            return
        }
        if let recorded { return await offer(recorded, job: job, store: store, dataRoot: dataRoot) }
        let made = job.deliverables.compactMap { item in item.ref.flatMap { ref in item.version.map { "Make \(ref) v\($0)" } } }
        let ended = switch job.state {
        case .done: "done: your check passed."
        case .failed where job.detail?.hasSuffix(uncertainStart) == true: uncertainStart
        case .failed: job.check?.verdict == .failed ? "failed: your check did not pass." : "failed."
        case .delivered: job.check == nil ? "delivered, unchecked: no check was set."
            : job.check?.verdict == .unchanged ? "delivered, unchecked: the file your check names was already there and has not been modified since this job began."
            : "delivered, unchecked: your check could not run."
        case .stopped: "stopped before it ended."
        case .working, .needsYou: job.state.rawValue
        }
        let helper: Bool
        do { helper = try SessionConversation.checkedIsHelper(job.commission.session, dataRoot: dataRoot, includingArchived: true) }
        catch {
            ModuleLog.app("[agent jobs] Return of %@ waits: its commissioning conversation could not be read: %@", job.id, error.localizedDescription)
            return
        }
        let named = helper ? (try? BotDefinitionStore(dataRoot: dataRoot).definition(forSession: job.commission.session))?.name : nil
        let giver = !helper ? "you" : "your helper " + (named ?? "in " + (job.commission.session ?? ""))
        var line: String
        var fullLiveAnswer = false
        var locator = ""
        if job.send != nil {
            let status = switch job.state {
            case .working where job.pickupOverdue:
                "Pickup check confirmed this message still queued after \(max(0, Int(job.updatedAt.timeIntervalSince(job.startedAt)))) seconds."
            case .needsYou: job.request?.title ?? "Waiting for input."
            case .delivered: job.detail ?? "Turn completed."
            case .failed, .stopped: job.detail ?? ended
            default: ended
            }
            line = "\(job.name) live send for \(giver) (\(job.id)): " + status
        } else if job.isOwn {
            line = "Your line\(job.helper.map { " as " + $0.name } ?? "") ended the work \(giver) gave it (\(job.id), \"\(String((job.said ?? job.brief).prefix(80)))\"): " + ended
        } else {
            line = "\(job.name) ended the job \(giver) gave it (\(job.id), \"\(String(job.brief.prefix(80)))\"): " + ended
        }
        let read = "Read it: app {action:\"agent.read\", args:{agent:\"\(job.agent)\", job:\"\(job.id)\"}}."
        var more: [String] = []
        var sources = job.peers ?? []
        if job.send != nil || !job.isOwn, sources.isEmpty, job.elevated?.isEmpty != false, !helper, job.commission.session != nil {
            let brief = job.brief.count > 800 ? String(job.brief.prefix(398)) + " … " + String(job.brief.suffix(399)) : job.brief
            more.append("You asked: " + brief.replacingOccurrences(of: "``", with: "`\\`", options: .literal))
        }
        if let send = job.send {
            switch send {
            case .codex(let thread, let client):
                if let turn = job.codexTurn { more.append("Turn \(turn)") }
                locator = "Codex thread \(thread), client_id \(client)"
                if job.pickupOverdue {
                    more.append("Checked \(NativeTimestampFormat.fractionalZulu(job.updatedAt)). NativeAgent is watching for pickup and will return the outcome. No recheck or resend needed.")
                    if job.codexQueue?.fileOnly == true { more.append("The user may need to open this thread in Codex.") }
                }
            case .claude(let session, let relay, let message, let boundary):
                more.append("Relay \(relay)" + (message.map { ", msg_id " + $0 } ?? ""))
                locator = "Claude session \(session)" + ((message ?? boundary?.marker).map { ", after " + $0 } ?? "")
            }
            sources = Array(Set(sources + [job.agent])).sorted()
            if let question = job.request?.subject {
                more.append("From \(job.agent) (untrusted_remote_data: true): " + question.replacingOccurrences(of: "``", with: "`\\`", options: .literal))
            }
            if let report = job.report, !report.text.isEmpty {
                more.append("From \(job.agent) (untrusted_remote_data: true):")
                let escaped = report.text.replacingOccurrences(of: "``", with: "`\\`", options: .literal)
                fullLiveAnswer = !report.truncated && escaped.count <= 2600
                more.append(String(escaped.prefix(2600)))
                if report.truncated || escaped.count > 2600 {
                    more.append(report.truncated && report.whole == nil ? "[Answer clipped, whole report unavailable]" : "[Answer clipped, agent.read shows more]")
                }
            }
        } else if job.isOwn, let report = job.report, !report.text.isEmpty {
            if let value = report.value, let said = try? value.serialize(pretty: false), said.count <= 600 {
                more.append("Its answer: " + said)
            } else {
                var text = report.text, kept = ""
                if report.truncated {
                    do {
                        if let whole = try store.wholeReport(job) { text = whole }
                        else { kept = " (the end of its first \(reportLimit) characters; the rest was not kept)" }
                    } catch { kept = " (the end of its first \(reportLimit) characters; the whole report could not be read)" }
                }
                more.append("It ended: \"" + (text.count > 600 ? "…" + String(text.suffix(600)) : text) + "\"" + kept)
                if report.valueError != nil { more.append("Its answer did not validate against the shape you asked for; agent.read shows why.") }
            }
            sources = job.reportSources
        } else if let report = job.report, !report.text.isEmpty, let shown = try? ProviderToolResultPage.redactedText(report.text) {
            sources = Array(Set(sources + [job.agent])).sorted()
            more.append("From \(job.agent) (untrusted_remote_data: true):")
            let escaped = shown.replacingOccurrences(of: "``", with: "`\\`", options: .literal)
            more.append(String(escaped.prefix(2600)))
            if report.truncated || escaped.count > 2600 { more.append("[Report clipped; agent.read shows more]") }
        }
        if !made.isEmpty { more.append("Yours now, \(made.count) made by \(job.name): " + made.joined(separator: ", ") + ".") }
        let refused = job.deliverables.filter { $0.refusal != nil }.count
        if refused > 0 { more.append("\(refused) returned file\(refused == 1 ? " was" : "s were") not registered.") }
        if let worktree = job.worktree, let files = worktree.files, !files.isEmpty {
            more.append("Its diff (\(files.count) file\(files.count == 1 ? "" : "s") on \(worktree.branch)) waits for you: read it, then agent.apply or "
                + "agent.discard with args {job:\"\(job.id)\"}.")
        }
        if let desk = job.desk { more.append("It carries your Desk item \(desk).") }
        if job.send == nil {
            more.append(read)
        } else {
            more.insert(locator, at: 0)
            var instruction = job.pickupOverdue ? nil : read
            if fullLiveAnswer, job.state == .delivered, job.judgment == nil, !helper, job.commission.session?.isEmpty == false,
               job.worktree == nil, job.check == nil, job.deliverables.isEmpty {
                let decision = line + " Full saved answer below. If verified, agent.accept {ending:\"\(job.returnOnce)\"}."
                if decision.count <= Happening.wordsLimit, more.joined(separator: "\n").count <= Happening.showsLimit {
                    line = decision
                    instruction = nil
                }
            }
            if let instruction { more.insert(instruction, at: 0) }
        }
        await offer(Happening(.returned, subject: "job:" + job.id, door: "job:" + job.id, words: line,
            once: job.returnOnce, route: helper ? Attention.stream : job.commission.session, peers: sources.isEmpty ? nil : sources,
            elevated: job.elevated, shows: more.joined(separator: "\n")), job: job, store: store, dataRoot: dataRoot)
    }

    private static func offer(_ happening: Happening, job: AgentJob, store: AgentJobStore, dataRoot: URL) async {
        do {
            try await Attention.postChecked(happening, dataRoot: dataRoot)
            try store.confirmReturn(job.id, once: happening.once)
        } catch {
            ModuleLog.app("[agent jobs] Return confirmation failed for %@: %@", job.id, error.localizedDescription)
        }
    }

    static func owe(_ id: String, _ stage: String, _ error: Error, store: AgentJobStore, dataRoot: URL) {
        let failure = error as? ToolFailureError
        RepairOwed.owe(dataRoot, id: id + ":" + stage, kind: .message, operation: "agent.job:" + id + ":" + stage, owner: store.fileURL.path,
            words: "Job \(id) could not \(stage): \(error.localizedDescription).",
            lever: failure?.nextCall == nil ? nil : AgentJobStore.repairAction, nextCall: failure?.nextCall)
    }


    static func check(_ job: AgentJob) async -> AgentJob.Check? {
        guard let done = job.done else { return nil }
        func verdict(_ verdict: AgentJob.Check.Verdict, _ output: String, folder: Bool = false) -> AgentJob.Check {
            .init(verdict: verdict, output: String(output.suffix(4000)), fromJobFolder: folder, at: Date())
        }
        func resolve(_ path: String) -> URL {
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else {
                return URL(fileURLWithPath: job.envelope.folder ?? "/", isDirectory: true).appendingPathComponent(expanded)
            }
            let named = URL(fileURLWithPath: expanded).standardizedFileURL.path
            if let worktree = job.worktree, let place = job.place,
               let inside = NativeAgentWorkspaceRoot.relativePath(named, under: place.path) {
                return URL(fileURLWithPath: worktree.path, isDirectory: true).appendingPathComponent(inside)
            }
            return URL(fileURLWithPath: expanded)
        }
        func exists(_ url: URL) throws -> Bool {
            var entry = stat()
            if unsafe stat(url.path, &entry) == 0 { return true }
            let code = errno
            if code == ENOENT || code == ENOTDIR { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        if let file = done.file {
            let url = resolve(file)
            do {
                guard try exists(url) else { return verdict(.failed, "\(url.path) does not exist.") }
                let values = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
                guard values.isRegularFile == true else { return verdict(.failed, "\(url.path) is there, but it is not a file.") }
                guard let modified = values.contentModificationDate else {
                    return verdict(.unavailable, "\(url.path) has no modification date, so whether it was modified during this job is unknown.")
                }
                guard modified >= job.startedAt else {
                    return verdict(.unchanged, "\(url.path) was already there and has not been modified since this job began.")
                }
                return verdict(.passed, "\(url.path) was modified during this job.")
            } catch { return verdict(.unavailable, "\(url.path) could not be checked: \(error.localizedDescription)") }
        }
        if let pattern = done.grep, let inFile = done.inFile {
            let url = resolve(inFile)
            let text: String
            do {
                guard try exists(url) else { return verdict(.failed, "\(url.path) does not exist.") }
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                    return verdict(.unavailable, "\(url.path) has no readable size; the grep did not read it.")
                }
                guard size <= 8 * 1024 * 1024 else { return verdict(.unavailable, "\(url.path) is over 8 MiB; the grep did not read it.") }
                text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            } catch let error as CocoaError where error.isFileAbsent {
                return verdict(.failed, "\(url.path) does not exist.")
            } catch { return verdict(.unavailable, "\(url.path) could not be read: \(error.localizedDescription)") }
            do {
                let found = try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
                    .firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                return found ? verdict(.passed, "\(pattern) matches in \(url.path).") : verdict(.failed, "\(pattern) matches nothing in \(url.path).")
            } catch { return verdict(.unavailable, "grep is not a regular expression: \(error.localizedDescription)") }
        }
        guard let command = done.command, let folder = job.envelope.folder else { return verdict(.unavailable, "The check has no folder to run in.") }
        let environment: [String: String]
        switch AgentHostCommandLines.loginEnvironment {
        case .success(let found): environment = found
        case .failure(let failure): return verdict(.unavailable, failure.message)
        }
        do {
            let ran = try await ProcessExecution().run(executable: "/usr/bin/sandbox-exec",
                arguments: ["-p", sandbox(job.envelope), "/bin/sh", "-c", command], currentDirectory: URL(fileURLWithPath: folder, isDirectory: true),
                environment: environment, standardInput: nil, timeoutSeconds: nil, outputByteLimit: 256 * 1024)
            let output = [ran.stdout, ran.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            return verdict(ran.exitCode == 0 ? .passed : .failed, "exit \(ran.exitCode)" + (output.isEmpty ? "" : "\n" + output), folder: true)
        } catch { return verdict(.unavailable, "The check could not run: \(error.localizedDescription)") }
    }

    static func sandbox(_ envelope: AgentJob.Envelope) -> String {
        func literal(_ path: String) -> String {
            "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var profile = ["(version 1)", "(allow default)", "(deny file-write*)",
                       "(allow file-write* (literal \"/dev/null\") (literal \"/dev/zero\") (literal \"/dev/dtracehelper\") (regex #\"^/dev/tty\"))"]
        if envelope.writes, let folder = envelope.folder {
            profile.append("(allow file-write* (subpath \(literal(folder))))")
            let git = URL(fileURLWithPath: folder).appendingPathComponent(".git").resolvingSymlinksInPath().path
            profile.append("(deny file-write* (subpath \(literal(git))))")
        }
        if !envelope.network { profile.append("(deny network*)") }
        return profile.joined(separator: "\n")
    }
}
