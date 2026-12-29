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
        let acceptance: String?
        let request: String?
        let asks: JobPermissionRequest.Asks?
        let label: String
        let message: String?
        let evidence: String?
        let commission: Presence.Commission
        let judgment: String?
        let judged: Bool
        let generation: Int
        let wait: AgentJob.Wait?
        let queueNote: String
        let stopAsked: Bool
        let inSight: Bool

        init(_ job: AgentJob) {
            id = job.id; agent = job.agent; name = job.name; own = job.isOwn
            state = job.state; brief = job.currentBrief; desk = job.desk; at = job.startedAt; helper = job.helper?.name
            scope = job.commission.session; once = job.returnOnce
            acceptance = job.acts.first { $0.kind == .accept }?.words
            updated = job.judgments?.last(where: { $0.ending == job.returnOnce })?.at ?? job.endedAt ?? job.updatedAt
            request = job.request.map { SHA256Hex.of(utf8: [$0.id, $0.title, $0.subject ?? ""].joined(separator: "\u{0}")) }
            asks = job.asks
            label = job.label
            message = job.messageSession == job.commission.session ? job.messageStanding?.datedWord : nil
            if !job.state.isTerminal { evidence = nil }
            else {
                evidence = [job.outcomeUnknown ? job.dispatchEvidence : nil, job.report?.text.isEmpty == false
                    ? job.report?.partial == true ? "partial answer kept" : "answer kept" : "no answer kept"].compactMap { $0 }.joined(separator: " · ")
            }
            commission = Presence.Commission(job)
            judgment = job.judgment
            judged = judgment != nil && job.restored != true
            generation = job.continued ?? 0
            wait = job.codexWait
            stopAsked = job.stopPending
            inSight = job.attempt?.sight == nil
            queueNote = (job.pickupOverdue ? " · pickup overdue" : "")
                + (job.codexWait == .queued && job.codexQueue?.fileOnly == true ? " · may need opening" : "")
        }

        var working: Bool { !state.isTerminal }
        var needsJudgment: Bool { state.isTerminal && judgment == nil }
        var title: String { AgentScreen.clip(AgentScreen.firstLine(brief), 100) }
        var status: String {
            let pass = generation > 0 ? " · continuation \(generation)" : ""
            return label + queueNote + pass + (stopAsked && wait != nil ? " · stop asked, not confirmed" : "")
        }
        var mark: Mark {
            let facts = [wait == nil ? once : status + ":" + once, request ?? "", label, judgment ?? "", evidence ?? "", brief]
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
