import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `NativeAgentEngine+DeskWork.swift` | A commission opened on the Desk: how it stands, its small checked answer, what is uncertain, its check, the whole saved answer read from the job, and the acts the user can do on the attempt shown |

extension NativeAgentEngine {
    static func deskWorkAnswer(_ job: AgentJob) -> String { "work-answer:" + job.id }

    func deskWorkFacts(_ job: AgentJob, now: Date, readingSources: inout [String: [String]]) -> JSONValue {
        let row = WorkOverviewRead.row(for: job), detail = "execution-detail:" + job.id
        func safe(_ words: String?) -> JSONValue { faceText(words.map(WorkOverviewRead.safe)) }
        let sources = WorkOverviewRead.sources(for: job)
        if !sources.isEmpty { for id in [detail, Self.deskWorkAnswer(job)] { readingSources[id] = sources } }
        var facts: [String: JSONValue] = ["kind": .string("execution"), "id": .string(job.id), "found": .bool(true), "title": .string(row.title),
            "asked": safe(job.currentBrief), "asking": safe(WorkOverviewRead.question(of: job)), "state": .string(row.stateLabel(at: now)),
            "at": .string(row.updatedAt), "progress": safe(job.state.isTerminal ? nil : job.progressNote),
            "uncertain": .array(job.uncertain.map { safe($0) }), "checkOutput": safe(job.check?.output),
            "detail": safe(job.detail == job.ended ? nil : job.detail)]
        facts["value"] = safe(AgentJobs.smallValue(job))
        facts["valueNote"] = safe(job.report?.valueError ?? AgentJobs.longValue(job))
        facts["helperSince"] = safe(AgentJobs.ran(job, dataRoot: dataRoot).since)
        facts["left"] = .array((job.left?.files ?? []).map(JSONValue.string))
        facts["leftCount"] = .int(Int64(job.left?.count ?? 0))
        facts["acts"] = .array(deskWorkActs(job).map { act in
            .object(["id": .string(act.kind.rawValue), "label": .string(act.label), "means": .string(act.means)])
        })
        facts["answer"] = .null
        if job.state.isTerminal, let report = job.report, !report.text.isEmpty || report.whole != nil {
            let words = WorkOverviewRead.safe(report.text)
            let held = report.whole != nil || words.utf8.count > PartFace.Block.inlineByteLimit
            facts["answer"] = .object(["key": .string(Self.deskWorkAnswer(job)), "text": held ? .null : .string(words),
                                       "revision": .string(report.whole ?? SHA256Hex.of(utf8: report.text)),
                                       "partial": .bool(report.partial == true)])
        }
        return .object(facts)
    }

    func deskWorkActs(_ job: AgentJob) -> [AgentJob.Act] { AgentJobs.acts(job, dataRoot: dataRoot).filter { !$0.judges } }

    func deskWorkKeys(_ job: AgentJob) -> [String: JSONValue] {
        var keys: [String: JSONValue] = [:]
        for act in deskWorkActs(job) {
            let call = PageKeyAction.calls(act.kind.rawValue, act.action, act.args.mapValues(PartFace.Value.init))
            keys["work-act:" + act.kind.rawValue] = .object(["actions": .array([call.json])])
        }
        if let card = job.request?.card, WorkOverviewRead.needsUser(job) { keys["work-asking"] = .object(["open": .string("card:" + card)]) }
        let read = PartFace.Call("agent.read", ["agent": .string(job.agent), "job": .string(job.id)])
        keys[Self.deskWorkAnswer(job)] = .object(["read": .object(read.input)])
        return keys
    }
}
