import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJobs+Assignment.swift` | The exact words a worker is given: the brief, what comes back, how this Mac will judge it in plain words, and what of an earlier session came along |

extension AgentJobs {
    private static let carriedBrief = 1_000
    private static let carriedAnswer = 2_000

    static func assignment(_ job: AgentJob, dataRoot: URL) -> String {
        [job.currentBrief, comesBack(from: job), judged(job), carried(into: job, dataRoot: dataRoot)].compactMap { $0 }.joined(separator: "\n\n")
    }

    private static func comesBack(from job: AgentJob) -> String {
        let answer = "Your last message goes back whole as the answer, so put the result itself in it."
        return job.isOwn || job.envelope.writes ? answer + " Name the files you made or changed, and say what you left undone." : answer
    }

    private static func judged(_ job: AgentJob) -> String? {
        guard let done = job.done else { return nil }
        let mac = job.isOwn ? "this Mac" : "the Mac that gave you this"
        let after = "When you finish, \(mac) checks the work itself: "
        let own = "Say what you checked yourself, and do not report this check as passed; only \(mac) knows its verdict."
        if done.command != nil {
            return "When you finish, \(mac) runs a check of its own on the work. You are not shown the check. " + own
        }
        if let file = done.file {
            return after + (named(file, for: job).map { "\($0) has to be made or changed during it. " }
                ?? "one file outside your folder, not named to you, has to be made or changed during it. ") + own
        }
        if let pattern = done.grep, let file = done.inFile {
            return after + (named(file, for: job).map { "\($0) has to hold text that matches the regular expression \"\(pattern)\". " }
                ?? "one file outside your folder, not named to you, has to hold the text it looks for. ") + own
        }
        return nil
    }

    private static func named(_ path: String, for job: AgentJob) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        if job.isOwn { return expanded }
        guard let folder = job.envelope.folder else { return nil }
        guard expanded.hasPrefix("/") else { return expanded.split(separator: "/").contains("..") ? nil : expanded + " in your folder" }
        let file = URL(fileURLWithPath: expanded).standardizedFileURL.path
        return [folder, job.place?.path].compactMap { $0 }.lazy.compactMap { NativeAgentWorkspaceRoot.relativePath(file, under: $0) }.first
            .map { $0 + " in your folder" }
    }

    static func startsFresh(_ job: AgentJob) -> Bool { job.follows != nil && job.codexThread == nil && job.send == nil }

    private static func carried(into job: AgentJob, dataRoot: URL) -> String? {
        guard startsFresh(job), let follows = job.follows else { return nil }
        let opening = "This goes on from work given to you earlier in another session, and you start without that session's conversation. "
        let prior: AgentJob?
        do { prior = try AgentJobStore(dataRoot: dataRoot).jobs().first { $0.id == follows.job } }
        catch { return opening + "The record of that work could not be read, so nothing else of it is here." }
        guard let prior else { return opening + "The record of that work is gone, so nothing else of it is here." }
        var lines = [opening + "What came along:", "It was asked: " + excerpt(prior.currentBrief, carriedBrief)]
        guard follows.attempt == nil || follows.attempt == prior.attempt?.id else {
            return (lines + ["That work has gone on since, so how it ended and what it answered are not here."]).joined(separator: "\n")
        }
        lines.append("How it ended: " + prior.ended)
        if let report = prior.report, !report.text.isEmpty {
            lines.append((report.partial == true ? "What it had said before it ended: " : "Its answer: ") + excerpt(report.text, carriedAnswer, clipped: report.truncated))
        } else { lines.append("No answer of it was recorded.") }
        if prior.envelope.writes { lines.append(priorFiles(prior, now: job)) }
        return lines.joined(separator: "\n")
    }

    private static func priorFiles(_ prior: AgentJob, now job: AgentJob) -> String {
        guard let worktree = prior.worktree else {
            return prior.envelope.folder == job.envelope.folder ? "You work in the same folder, with whatever it left there."
                : "What it changed is in another folder and is not here."
        }
        return worktree.applied != nil ? "What it changed was taken into the repository; whether your copy holds it depends on when it was committed there."
            : worktree.discarded == true ? "What it changed was thrown away and is not here." : "What it changed is on a branch of its own and is not in your copy."
    }

    private static func excerpt(_ text: String, _ limit: Int, clipped: Bool = false) -> String {
        let cut = text.count > limit
        return (cut || clipped ? "(an excerpt, its first \(min(limit, text.count)) characters) " : "") + "\"" + String(text.prefix(limit)) + "\""
    }
}
