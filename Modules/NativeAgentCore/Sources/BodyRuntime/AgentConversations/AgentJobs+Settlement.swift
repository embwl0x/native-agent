import SenseCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `AgentJobs+Settlement.swift` | Consume runner events, verify deliverables and settle the recorded job. |

extension AgentJobs {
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
                    // A stop that landed while the door was still starting found no run to end. Its session is known only now, so it is
                    // ended here: the agent's stop owns the record, and the organ must not go on working behind it.
                    do {
                        if try store.job(id).stoppedByHer == true {
                            if let runner {
                                do { try await runner.cancel(session: session) }
                                catch { owe(id, "stop a job that was stopped while it started", error, store: store, dataRoot: dataRoot) }
                                return
                            }
                            // The agent's own line has no session to cancel: ending this flight ends its producer at the stream's next read.
                            await AgentJobFlights.shared.take(id, dataRoot: dataRoot)?.task.cancel()
                        }
                    } catch { owe(id, "read a job as it started", error, store: store, dataRoot: dataRoot) }
                case .working(let note):
                    keep(id, store: store, dataRoot: dataRoot) { $0.state = .working; $0.request = nil; $0.note = String(note.prefix(500)) }
                case .needsYou(let request): keep(id, store: store, dataRoot: dataRoot) { $0.state = .needsYou; $0.request = request }
                case .deliverable(let deliverable):
                    if !receive(id, deliverable, store: store, dataRoot: dataRoot, register: register) { receiptFailed = true }
                case .ended(let ended, let session): outcome = ended; terminalSession = session
                }
                if outcome != nil { break }
            }
        } catch is CancellationError {
        } catch { outcome = .failed("\(error.localizedDescription). Its organ's outcome is unknown; nothing was resent.") }
        // The agent's stop already owns the record.
        guard !Task.isCancelled else { return }
        await settle(id, outcome ?? .failed("The job door closed without a terminal event; its outcome is unknown."), store: store, dataRoot: dataRoot,
                     register: register, receiptFailed: receiptFailed, terminalSession: terminalSession)
    }

    /// One event's bookkeeping failing does not end the organ's work: it is owed to the store's owner and the flight goes on.
    @discardableResult
    static func keep(_ id: String, store: AgentJobStore, dataRoot: URL, _ change: (inout AgentJob) -> Void) -> Bool {
        do {
            try store.update(id) { guard !$0.state.isTerminal else { return }; change(&$0) }
            return true
        } catch {
            owe(id, "keep an event", error, store: store, dataRoot: dataRoot)
            return false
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
        return keep(id, store: store, dataRoot: dataRoot) {
            $0.deliverables += kept
            if let text = deliverable.report {
                $0.report = .init(text: String(text.prefix(reportLimit)), truncated: text.count > reportLimit,
                                  model: deliverable.model, sources: job.isOwn ? deliverable.sources : nil, whole: whole)
            }
        }
    }

    static func settle(_ id: String, _ outcome: JobOutcome, store: AgentJobStore, dataRoot: URL,
                       register: AgentJobRegistrar, receiptFailed: Bool = false, terminalSession: String? = nil) async {
        var job: AgentJob
        do { job = try store.job(id) } catch { return owe(id, "read at its end", error, store: store, dataRoot: dataRoot) }
        guard !job.state.isTerminal else { return }
        // A finished repo job's diff is captured first, so the check judges the branch as it will be read and applied.
        var captured: (worktree: AgentJob.Worktree, deliverable: AgentJob.Deliverable?)?
        if outcome == .finished, let worktree = job.worktree {
            let diff = await capture(job, worktree, dataRoot: dataRoot, register: register)
            captured = diff
            job.worktree = diff.worktree
        }
        let terminalCheck: AgentJob.Check?
        if outcome == .finished, !receiptFailed, captured?.deliverable?.refusal == nil, !job.deliverables.contains(where: { $0.refusal != nil }) {
            guard !Task.isCancelled else { return }
            terminalCheck = await check(job)
        } else {
            terminalCheck = nil
        }
        let ended: AgentJob
        do {
            ended = try store.update(id) {
                guard !$0.state.isTerminal else { return }
                if let terminalSession { $0.session = terminalSession }
                if let captured {
                    $0.worktree = captured.worktree
                    if let row = captured.deliverable { $0.deliverables.append(row) }
                }
                $0.check = terminalCheck
                $0.request = nil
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
                    case nil: $0.state = .delivered; $0.detail = "Delivered, unchecked: no check was set."
                    }
                case .failed(let why): $0.state = .failed; $0.detail = "Its door reported a failure: " + why
                case .stopped(let why):
                    $0.state = .stopped
                    if !$0.isOwn { $0.stoppedByHer = false }
                    $0.detail = "Stopped: " + why
                }
            }
        } catch { return owe(id, "record its end", error, store: store, dataRoot: dataRoot) }
        guard ended.state.isTerminal, ended.stoppedByHer != true else { return }
        wake(ended, dataRoot: dataRoot)
    }

    /// The job returns to the conversation that commissioned it: a `returned` happening carrying the commissioning turn's steering. The line is the stem's
    /// own words, never the organ's or its door's; the agent's own line's answer is the agent's and rides along.
    static func wake(_ job: AgentJob, dataRoot: URL) {
        let made = job.deliverables.compactMap { item in item.ref.flatMap { ref in item.version.map { "Make \(ref) v\($0)" } } }
        let ended = switch job.state {
        case .done: "done: your check passed."
        case .failed: job.check?.verdict == .failed ? "failed: your check did not pass." : "failed."
        case .delivered: job.check == nil ? "delivered, unchecked: no check was set." : "delivered, unchecked: your check could not run."
        case .stopped: "stopped before it ended."
        case .working, .needsYou: job.state.rawValue
        }
        let line = job.isOwn ? "Your line ended the work you gave it (\(job.id), \"\(String(job.brief.prefix(80)))\"): " + ended
            : "\(job.name) ended the job you gave it (\(job.id), \"\(String(job.brief.prefix(80)))\"): " + ended
        var more: [String] = []
        var sources = job.peers ?? []
        if job.isOwn, let report = job.report, !report.text.isEmpty {
            more.append("It said: \"" + String(report.text.prefix(600)) + (report.text.count > 600 ? "…" : "") + "\"")
            sources = job.reportSources
        }
        if !made.isEmpty { more.append("Yours now, \(made.count) made by \(job.name): " + made.joined(separator: ", ") + ".") }
        let refused = job.deliverables.filter { $0.refusal != nil }.count
        if refused > 0 { more.append("\(refused) returned file\(refused == 1 ? " was" : "s were") not registered.") }
        if let worktree = job.worktree, let files = worktree.files, !files.isEmpty {
            more.append("Its diff (\(files.count) file\(files.count == 1 ? "" : "s") on \(worktree.branch)) waits for you: read it, then agent.apply or "
                + "agent.discard with args {job:\"\(job.id)\"}.")
        }
        if let desk = job.desk { more.append("It carries your Desk item \(desk).") }
        more.append("Read it: app {action:\"agent.read\", args:{agent:\"\(job.agent)\", job:\"\(job.id)\"}}.")
        // The once key is the job and its outcome, which the return re-checks against the job's record before it runs.
        Attention.post(Happening(.returned, subject: "job:" + job.id, door: "job:" + job.id, words: line,
            once: "job:" + job.id + ":" + job.state.rawValue, route: job.commission.session, peers: sources.isEmpty ? nil : sources, elevated: job.elevated,
            shows: more.joined(separator: "\n")), dataRoot: dataRoot)
    }

    static func owe(_ id: String, _ stage: String, _ error: Error, store: AgentJobStore, dataRoot: URL) {
        let next = ToolFailureError.call("app", ["action": .string("files.read"), "args": .object(["path": .string(store.fileURL.path)])])
        RepairOwed.owe(dataRoot, id: id + ":" + stage, kind: .message, operation: "agent.job:" + id + ":" + stage, owner: store.fileURL.path,
            words: "Job \(id) could not \(stage): \(error.localizedDescription).",
            lever: "Repair \(store.fileURL.path), then read the job; the organ's work is never resent to repair bookkeeping.", nextCall: next)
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
            // A path in the agent's checkout names the same file in the job's worktree: the job's own copy of the agent's repository.
            let named = URL(fileURLWithPath: expanded).standardizedFileURL.path
            if let worktree = job.worktree, let place = job.place,
               let inside = NativeAgentWorkspaceRoot.relativePath(named, under: place.path) {
                return URL(fileURLWithPath: worktree.path, isDirectory: true).appendingPathComponent(inside)
            }
            return URL(fileURLWithPath: expanded)
        }
        if let file = done.file {
            let url = resolve(file)
            return FileManager.default.fileExists(atPath: url.path) ? verdict(.passed, "\(url.path) exists.")
                : verdict(.failed, "\(url.path) does not exist.")
        }
        if let pattern = done.grep, let inFile = done.inFile {
            let url = resolve(inFile)
            guard FileManager.default.fileExists(atPath: url.path) else { return verdict(.failed, "\(url.path) does not exist.") }
            let text: String
            do {
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                    return verdict(.unavailable, "\(url.path) has no readable size; the grep did not read it.")
                }
                guard size <= 8 * 1024 * 1024 else { return verdict(.unavailable, "\(url.path) is over 8 MiB; the grep did not read it.") }
                text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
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
