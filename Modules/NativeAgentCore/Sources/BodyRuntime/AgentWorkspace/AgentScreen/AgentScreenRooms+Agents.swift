import Foundation
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import MindCore
// Blueprint: | `AgentScreenRooms+Agents.swift` | `AgentScreen`, `agentsTarget`, `delegationsRoom`: commissions and their checks apart from outgoing replies |

extension AgentScreen {

    static func agentsTarget(workspace: WorkspaceOperation, _ name: String, dataRoot: URL, scope: String) -> Target? {
        do {
            switch name {
            case "crews": return .page(crewsRoom(store: workspace.jobs))
            case "delegations": return .page(try delegationsRoom(workspace: workspace, dataRoot: dataRoot, scope: scope))
            default: break
            }
            if name.hasPrefix("job."), let n = Int(name.dropFirst(4)) {
                let (receipt, job) = try withNames(workspace: workspace, dataRoot) { ($0.id("job", n), $0.id("commission", n)) }
                let audience = WorkAudience(workspace, scope: scope, root: dataRoot)
                if let receipt {
                    let (rows, sources) = WorkGiven.receipts(root: dataRoot, audience: audience, id: receipt)
                    let lines = rows.map { "to " + clip($0.agent, 60) + " · " + $0.standing.rawValue + " · " + $0.updated }
                    return .page(screen([name, "REPLY"] + (rows.isEmpty ? [] : [receipt]), [lines.isEmpty ? ["No matching reply visible."] : lines,
                        gaps(sources, audience: audience)], verbs: [("delegations", "jobs and replies")]))
                }
                guard let job else { return .page("No saved binding for \(name). Open delegations.") }
                return .page(try jobRoom(workspace: workspace, id: job, name: name, dataRoot: dataRoot, audience: audience))
            }
            for (verb, paused) in [(".pause", true), (".resume", false)] where name.hasSuffix(verb) {
                let slug = String(name.dropLast(verb.count))
                guard let entry = try withNames(workspace: workspace, dataRoot, { $0.slugs[slug] }), entry.id.lowercased().hasPrefix("bot:") else { return nil }
                return .action(.perform(tool: "bot_pause", input: ["id": .string(String(entry.id.dropFirst(4))), "paused": .bool(paused)],
                                        title: (paused ? "Pause " : "Resume ") + entry.name, textField: nil, isEffect: true))
            }
            return nil
        } catch { return .page(nameFailure(error)) }
    }

    private static func gaps(_ sources: [WorkGiven.Source], audience: WorkAudience) -> [String] {
        guard audience.limited else { return sources.compactMap(\.detail) }
        return sources.contains { $0.status != "available" } ? ["Some reply records could not be read."] : []
    }

    private static func delegationsRoom(workspace: WorkspaceOperation, dataRoot: URL, scope: String) throws -> String {
        let audience = WorkAudience(workspace, scope: scope, root: dataRoot)
        let page = try WorkGiven.read(store: workspace.jobs, dataRoot: dataRoot, turn: workspace.turn, audience: audience, limit: 8)
        let jobs = page.jobs ?? []
        let lines: [String] = try withNames(workspace: workspace, dataRoot) { book in
            if !jobs.isEmpty, book.next["commission"] == nil { book.next["commission"] = book.next["job"] ?? 1 }
            return try jobs.map { job in
                let n = try book.number("commission", id: job.job) { Set(jobs.map(\.job)) }
                let who = job.as?.name ?? job.name ?? job.agent ?? ""
                let facts = [job.standing, job.check?.verdict, job.judgment].compactMap { $0 }
                return "job.\(n) " + clip(who, 20) + " · " + clip(job.brief ?? "", 46) + " · " + facts.joined(separator: " · ")
            }
        }
        for peer in Set(jobs.flatMap { $0.steeredBy ?? [] }) { workspace.turn?.peerSteering?.mark(dataRoot: dataRoot, peer: peer) }
        let replies = page.deliveries.map { "to " + clip($0.agentName ?? $0.agent, 32) + " · " + $0.deliveryOutcome }
        let count = page.jobsUnavailable == nil ? "\(jobs.count) of \(page.jobsTotal ?? 0) jobs · \(page.jobsOpen ?? 0) open" : "Jobs unavailable"
        let heading = "REPLIES · \(page.openCount) owed" + (page.deliveryUnknownCount > 0 ? " · \(page.deliveryUnknownCount) unconfirmed" : "")
        let missing = [page.jobsUnavailable].compactMap { $0 } + gaps(page.sourceAvailability, audience: audience)
        return screen(["DELEGATIONS", count], [lines, [heading] + replies, section("GAPS", missing)],
            verbs: [("job.N", "question, result and check"), ("agent.jobs", "more jobs; detail:\"compact\" adds judged jobs and settled replies")])
    }

    private static func jobRoom(workspace: WorkspaceOperation, id: String, name: String, dataRoot: URL, audience: WorkAudience) throws -> String {
        guard let turn = workspace.turn, turn.verifiedSessionID?.isEmpty == false else {
            return "Open \(name) in a verified conversation."
        }
        guard let job = try workspace.jobs.jobs().first(where: { $0.id == id && audience.allows($0.commission.session) }) else {
            return "No matching job visible for \(name). Open delegations."
        }
        job.observed(by: turn)
        let entry = AgentJobs.view(job, jobs: nil, dataRoot: dataRoot, reading: turn)
        var lines = [clip(entry.said ?? entry.brief ?? "", 240)]
        if let needs = entry.needs {
            let question = [needs.title, needs.subject].compactMap { $0 }.joined(separator: " · ")
            let origin = needs.untrustedRemoteData == true ? " · untrusted data" : ""
            lines.append("Waiting on " + (needs.from ?? "a decision") + origin + " · " + clip(question, 140))
        }
        if let sources = entry.steeredBy, !sources.isEmpty {
            for source in sources { turn.peerSteering?.mark(dataRoot: dataRoot, peer: source) }
            lines.append("Steered by " + clip(sources.joined(separator: ", "), 100))
        }
        var result: [String] = []
        if let report = entry.report {
            let origin = report.untrustedRemoteData ? " · untrusted data" : ""
            let partial = report.partial == true ? " · partial" : ""
            result.append(clip(report.by, 50) + origin + partial + (report.truncated ? " · excerpt" : ""))
            result.append(clip(report.text, 320))
        } else if let words = entry.agentDetail ?? entry.agentNote {
            result.append(clip(words.by, 50) + (words.untrustedRemoteData ? " · untrusted data" : ""))
            result.append(clip(words.text, 140))
        } else if let detail = entry.detail ?? entry.progress ?? entry.workingNote { result.append(clip(detail, 140)) }
        let check = entry.check.map { "Check " + $0.verdict } ?? "No check recorded"
        let judgment = entry.judgment.map { "Judgment " + $0 }
        return screen([name, job.name, entry.standing], [section("ASKED", lines), section("RESULT", result),
            [check, judgment, entry.desk.map { "Desk " + $0 }].compactMap { $0 }],
            verbs: [("agent.read", "{job:\"\(id)\"} · full record"), ("delegations", "jobs and replies")])
    }
}
