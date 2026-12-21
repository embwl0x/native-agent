import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJobs+Continue.swift` | agent.job self with continue: an ended line of the agent's own, started from this conversation, takes its next turn in its own conversation under the same id, keeping what it was born with and narrowed by the continuing turn's file access and peer sources, in one locked write that saves its next words first. |

extension AgentJobs {
    static let bornWith = lineOnly + ["done", "desk", "where", "reach"]

    static func carryOn(_ input: [String: JSONValue], brief: String, verified: String?,
                        limits: (peers: [String], elevated: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling),
                        service: AgentJobService, register: @escaping AgentJobRegistrar) async -> JSONValue {
        let id = (input["continue"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard AgentJob.isID(id) else {
            return refused("invalid_args", "continue is the id of an ended line of your own from agent.job, job-<uuid>. Nothing was started.", path: "continue")
        }
        for key in bornWith where input[key] != nil && input[key] != .null {
            return refused("invalid_args", "A continued line keeps what it was born with, its hands and its shape; \(key) is not given with continue. Nothing was started.",
                path: key)
        }
        guard let scope = verified, !scope.isEmpty else {
            return refused("invalid_args", "continue needs this chat's conversation, which this call does not have. Nothing was started.", path: "continue")
        }
        let store = service.store, dataRoot = service.dataRoot, line = service.ownLine
        let job: AgentJob
        do { job = try store.job(id) } catch { return refused("unknown_job", error.localizedDescription + " Nothing was started.", path: "continue") }
        let current: Bool
        do { current = try DataRootLife.isCurrent(job.lifeID, in: dataRoot) }
        catch { return failed("This data root's life could not be read: \(error.localizedDescription). Nothing was started.", effects: "none") }
        let refusal: String? = !job.isOwn ? "\(id) went to \(job.name); only your own lines are continued. Give \(job.name) new work with agent.job."
            : job.id == scope || job.session == scope ? "\(id) is this line itself."
            : job.commission.session != scope ? "\(id) was started from another conversation; only the conversation that started a line continues it."
            : job.stoppedByHer == true ? "You stopped \(id), and a line you stop stays stopped. Give the work again with agent.job."
            : !current ? "\(id) ran in an earlier life of this data root. Give the work again with agent.job."
            : nil
        if let refusal { return refused("not_continued", refusal + " Nothing was started.", path: "continue") }
        guard job.state.isTerminal else { return working(id) }
        let peers = Array(Set(limits.peers + limits.elevated)), elevated = limits.elevated, fileAccess = limits.fileAccess
        let ending = job.returnOnce
        let opening: AgentJobFlights.Reopening
        do {
            opening = try await AgentJobFlights.shared.reopen(id, dataRoot: dataRoot, {
                try store.reopen(id) { job in
                    guard job.isOwn, job.state.isTerminal, job.stoppedByHer != true, job.commission.session == scope,
                          try DataRootLife.isCurrent(job.lifeID, in: dataRoot) else { return false }
                    guard job.returnOnce == ending else { return false }
                    if job.judgment == nil {
                        try job.judge(.continued, once: ending, session: scope, evidence: "next brief:" + SHA256Hex.of(utf8: brief),
                                      steering: peers.sorted())
                    }
                    let carried = Set((job.peers ?? []) + peers + (job.report?.sources ?? []))
                    job.peers = carried.isEmpty ? nil : carried.sorted()
                    job.fileAccess = job.fileAccess.map { $0.intersecting(fileAccess) } ?? fileAccess
                    job.state = .working
                    job.continued = (job.continued ?? 0) + 1
                    job.said = brief
                    job.startedAt = Date()
                    job.endedAt = nil
                    job.report = nil
                    job.check = nil
                    job.request = nil
                    job.note = nil
                    job.receivedIn = nil
                    job.returnOwed = nil
                    job.deliverables.removeAll { $0.ref == nil }
                    job.detail = "Continued in its own conversation with what you gave it next."
                    return true
                }
            }) { opened in
                if let decision = opened.judgments?.last, decision.ending == ending, decision.choice == .continued {
                    decision.record(root: dataRoot)
                }
                await consume(id, line.next(opened, elevated: elevated), dataRoot: dataRoot, register: register)
            }
        } catch { return failed("\(id) could not be continued: \(error.localizedDescription). Nothing was started.", effects: "none") }
        switch opening {
        case .flying: return working(id)
        case .refused:
            return refused("not_continued", "\(id) changed as you asked; read it with agent.read before continuing it. Nothing was started.", path: "continue")
        case .flew:
            return .object(["status": .string("continued"), "state": .string(AgentJob.State.working.rawValue), "job": .string(id),
                "agent": .string(AgentJob.own), "sent": .bool(true), "completed": .bool(false),
                "detail": .string("""
                    Your line took what you gave it next as its next turn in its own conversation \(id), where it knows everything it did. \
                    It works again under the same id and its answer returns when it ends, as it did before.
                    """),
                "read_with": .object(["action": .string("agent.read"), "args": .object(["agent": .string(AgentJob.own), "job": .string(id)])]),
                "await_with": .object(["action": .string("agent.read"), "args": .object(["await_jobs": .array([.string(id)])])]),
                "stop_with": .object(["action": .string("agent.cancel"), "args": .object(["agent": .string(AgentJob.own), "job": .string(id)])])])
        }
    }

    private static func working(_ id: String) -> JSONValue {
        .object(["status": .string("refused"), "reason": .string("working"), "effects": .string("none"), "sent": .bool(false),
            "argument_path": .string("continue"), "detail": .string("\(id) is working; wait for it with await_with, then continue it. Nothing was started."),
            "await_with": .object(["action": .string("agent.read"), "args": .object(["await_jobs": .array([.string(id)])])])])
    }
}
