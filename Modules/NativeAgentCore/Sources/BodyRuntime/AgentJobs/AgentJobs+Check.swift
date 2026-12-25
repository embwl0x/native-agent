import Foundation
import Darwin
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJobs+Check.swift` | The check a commission asked for, as its own step: started, seen, stopped, cut off and run again apart from the work it checks |

extension AgentJobs {
    static func checked(_ job: AgentJob, store: AgentJobStore, dataRoot: URL) async throws -> AgentJob? {
        let flights = AgentJobFlights.shared, id = job.id
        let verdict: AgentJob.Check?
        if job.done?.command == nil {
            verdict = await check(job)
        } else if let started = job.checking {
            verdict = .init(verdict: .cutOff, output: "This check started \(NativeTimestampFormat.fractionalZulu(started.startedAt)) and the app closed before "
                + "it finished. It was not run again.", fromJobFolder: false, at: Date())
        } else {
            if await flights.isLeaving(dataRoot) { return nil }
            let running = try store.update(id) { $0.checking = $0.done?.command.map { .init(what: $0, startedAt: Date()) } }
            let work = Task { await check(running) }
            await flights.steer(id, dataRoot: dataRoot) { _ in work.cancel() }
            verdict = await work.value
            if verdict?.verdict == .unfinished, await flights.isLeaving(dataRoot) { return nil }
        }
        return try store.update(id) { $0.check = verdict; $0.checking = nil }
    }

    static func checkAgain(_ id: String, attempt: String?, turn: Turn, dataRoot: URL) async throws -> JSONValue {
        let store = AgentJobStore(dataRoot: dataRoot)
        let job = try store.job(id)
        guard turn.doorPreview == nil, turn.personAct != nil || job.permitsJudgment(turn) else {
            throw ToolFailureError("This conversation cannot run that check. Nothing was run.", effects: .none)
        }
        let opening = try await retake(job, attempt: attempt, dataRoot: dataRoot, when: { $0.canCheckAgain }, clearing: { $0.check = nil }) { opened in
            await settle(opened.id, .finished, store: store, dataRoot: dataRoot, register: AppToolExecutor.jobRegistrar(dataRoot: dataRoot))
        }
        guard case .flew = opening else {
            return try untouched(try store.job(id), "Its check cannot be run again as it stands now. Nothing was run.", turn: turn, dataRoot: dataRoot)
        }
        turn.openedJob(id)
        let checked = try store.job(id)
        checked.observed(by: turn)
        var entry = view(checked, jobs: nil, dataRoot: dataRoot, reading: turn)
        entry.detail = "The check is running again on what the job left. Its verdict comes back as this job's ending."
        return try entry.answer(status: "checking", ["effects": .string("occurred")])
    }

    static func retake(_ job: AgentJob, attempt: String?, dataRoot: URL, when allowed: @escaping @Sendable (AgentJob) -> Bool,
                       clearing: @escaping @Sendable (inout AgentJob) -> Void = { _ in },
                       _ body: @escaping @Sendable (AgentJob) async -> Void) async throws -> AgentJobFlights.Reopening {
        let store = AgentJobStore(dataRoot: dataRoot), id = job.id, seen = attempt ?? job.attempt?.id
        return try await AgentJobFlights.shared.reopen(id, dataRoot: dataRoot, {
            try store.reopen(id) { job in
                guard allowed(job), job.attempt?.id == seen, try DataRootLife.isCurrent(job.lifeID, in: dataRoot) else { return false }
                job.state = .working
                job.endedAt = nil
                job.returnOwed = nil
                job.receivedIn = nil
                job.retaken = (job.retaken ?? 0) + 1
                job.say(.detail, nil)
                clearing(&job)
                return true
            }
        }, body)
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
        } catch {
            guard Task.isCancelled else { return verdict(.unavailable, "The check could not run: \(error.localizedDescription)") }
            let seen = (error as? ProcessRunCancellation).map { [$0.result.stdout, $0.result.stderr].filter { !$0.isEmpty }.joined(separator: "\n") } ?? ""
            return verdict(.unfinished, "The check was stopped before it finished." + (seen.isEmpty ? "" : "\n" + seen), folder: !seen.isEmpty)
        }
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
