import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentScreen+Jobs.swift` | Read and render owner job progress |

extension AgentScreen {
    struct JobGlance: Sendable {
        let id: String
        let agent: String
        let name: String
        let own: Bool
        let state: AgentJob.State
        let brief: String
        let desk: String?
        let at: Date
        let updated: Date
        let helper: String?
        let scope: String?
        let once: String
        let request: String?
        let check: String?
        let evidence: String?
        let session: String?
        let judgment: String?
        let generation: Int
        let wait: AgentJob.Wait?
        let queueNote: String

        init(_ job: AgentJob) {
            id = job.id; agent = job.agent; name = job.name; own = job.isOwn
            state = job.state; brief = job.currentBrief; desk = job.desk; at = job.startedAt; helper = job.helper?.name
            scope = job.commission.session; once = job.returnOnce
            updated = job.judgments?.last(where: { $0.ending == job.returnOnce })?.at ?? job.endedAt ?? job.updatedAt
            request = job.request.map { SHA256Hex.of(utf8: [$0.id, $0.title, $0.subject ?? ""].joined(separator: "\u{0}")) }
            check = job.check?.verdict.rawValue
            if !job.state.isTerminal { evidence = nil }
            else if job.detail?.contains("sight was lost") == true {
                evidence = (job.dispatchEvidence ?? "lost sight") + " · outcome unverified"
            }
            else if job.detail?.hasSuffix(AgentJobs.uncertainStart) == true { evidence = "start unconfirmed" }
            else { evidence = job.report?.text.isEmpty == false ? "report recorded" : "no report" }
            session = job.send?.session ?? job.codexThread ?? job.session
            judgment = job.judgment
            generation = job.continued ?? 0
            wait = job.codexWait
            queueNote = (job.pickupOverdue ? " · pickup overdue" : "")
                + (job.codexWait == .queued && job.codexQueue?.fileOnly == true ? " · may need opening" : "")
        }

        var working: Bool { !state.isTerminal }
        var needsJudgment: Bool { state.isTerminal && judgment == nil }
        var title: String { AgentScreen.clip(AgentScreen.firstLine(brief), 100) }
        var status: String {
            let pass = generation > 0 ? " · continuation \(generation)" : ""
            let requestID = request.map { " " + String($0.prefix(8)) } ?? ""
            let decision = state == .needsYou ? " · decision requested" + requestID : ""
            return (wait?.label ?? state.rawValue) + queueNote + pass + decision
        }
        var mark: Mark {
            let facts = [wait == nil ? once : status + ":" + once, request ?? "", check ?? "", judgment ?? "", evidence ?? "", brief]
            return Mark(fp: SHA256Hex.of(Data(facts.joined(separator: "\u{0}").utf8)),
                        line: status + (judgment.map { " · " + $0 } ?? ""), at: updated.timeIntervalSince1970)
        }
    }

    static func jobRows(store: AgentJobStore, now: Date, _ keep: (JobGlance) -> Bool, empty: String) -> [String] {
        do {
            let rows = try store.glances().filter(keep).prefix(10)
            return rows.isEmpty ? [empty] : rows.map { job in
                pad(job.helper.map { clip($0, 8) } ?? (job.own ? "line" : clip(job.name, 8)), 10) + clip(firstLine(job.brief), 44) + " · " + job.status + " · "
                    + age(now.timeIntervalSince(job.at)) + " · agent.read {agent:\"\(job.agent)\", job:\"\(job.id)\"}"
            }
        } catch { return ["your jobs could not be read: " + error.localizedDescription] }
    }

    static func crewsRoom(store: AgentJobStore, now: Date = Date()) -> String {
        screen(["CREWS", "your own lines"], [jobRows(store: store, now: now, { $0.own }, empty: "no lines yet")],
            verbs: [("agent.job {agent:\"self\", brief, instructions? or as?, model?, from?, result?}", "start a line of your own"), ("agent.jobs {agent:\"self\"}", "list them")])
    }
}
