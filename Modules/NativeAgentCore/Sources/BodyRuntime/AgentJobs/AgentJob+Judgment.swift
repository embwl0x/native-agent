import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MindCore
import DeskCore
// Blueprint: | `AgentJob+Judgment.swift` | Attribute the act that changed an exact ending without changing its delivery |

extension DeskState {
    func commissionItem(_ value: String) -> DeskItem? {
        let ref = Self.reference(value)
        guard !ref.isEmpty else { return nil }
        let matches = items.filter { $0.handle == ref || $0.alias == ref }
        return matches.count == 1 ? matches.first : nil
    }
}

extension AgentJob {
    struct Judgment: Codable, Sendable, Equatable {
        enum Choice: String, Codable, Sendable {
            case accepted, continued, released
            case handedToUser = "handed to user"
        }
        let ending: String
        let choice: Choice
        let session: String?
        let at: Date
        let evidence: String
        let steering: [String]
        let report: String?

        func record(root: URL) {
            let id = "judgment:" + ending
            var refs = [Experience.Ref(source: "agents/jobs", id: ending), Experience.Ref(source: "act", id: evidence)]
            if let session { refs.append(.init(source: "conversation", id: session)) }
            if let report { refs.append(.init(source: "report digest", id: report)) }
            let act = Experience(id: id, kind: .act, evidence: refs,
                outcome: .init(domain: "job", status: choice.rawValue, effects: .occurred, at: NativeTimestampFormat.fractionalZulu(at)),
                steeredBy: steering)
            ExperienceStore.record(root, id, [.begin(act, once: true)])
        }
    }

    var judgment: String? {
        if stoppedByHer == true { return "released" }
        if restored == true { return "restored · no live return" }
        return judgments?.last(where: { $0.ending == returnOnce })?.choice.rawValue
    }

    mutating func judge(_ choice: Judgment.Choice, once: String, session: String?, evidence: String, steering: [String]) throws {
        guard state.isTerminal, returnOnce == once, judgment == nil else {
            throw AgentJobStore.Failure(message: "This ending changed or was already judged. Read the current job before deciding.")
        }
        let digest = report.map { $0.whole ?? SHA256Hex.of(utf8: $0.text) }
        let decision = Judgment(ending: once, choice: choice, session: session, at: Date(), evidence: evidence, steering: steering, report: digest)
        judgments = (judgments ?? []) + [decision]
    }

    func permitsJudgment(_ turn: Turn) -> Bool {
        guard turn.doorPreview == nil, turn.personAct == nil else { return false }
        if turn.originPrincipal.hasPrefix("agent:") || turn.untrustedSteering || turn.workingHelper != nil || PeerDataTaint.attestedPeerID(turn: turn) != nil
            || turn.verifiedSessionID.map(Self.isID) == true {
            return turn.verifiedSessionID != nil && commission.session == turn.verifiedSessionID
        }
        return true
    }
}

extension AgentJobStore {
    static func commissionDesk(_ value: String?, root: URL) async -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let state = try? await DeskStore(dataRoot: root).liveState()
        return state?.commissionItem(raw)?.handle ?? raw
    }

    @discardableResult
    func judge(_ job: AgentJob, _ choice: AgentJob.Judgment.Choice, turn: Turn, evidence: String) throws -> AgentJob {
        guard job.permitsJudgment(turn) else { throw Failure(message: "This conversation cannot judge that ending.") }
        let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        let steering = turn.steeringStamp()
        let saved = try update(job.id) {
            guard try DataRootLife.isCurrent($0.lifeID, in: root) else { throw Failure(message: "That job belongs to a previous life.") }
            try $0.judge(choice, once: job.returnOnce, session: turn.verifiedSessionID, evidence: evidence, steering: steering)
        }
        saved.judgments?.last?.record(root: root)
        return saved
    }

    func accept(_ ending: String, turn: Turn) -> JSONValue {
        do {
            guard let job = try jobs().first(where: { $0.returnOnce == ending && $0.state.isTerminal && $0.permitsJudgment(turn) }) else {
                return AgentJobs.refused("unknown_ending", "Use the exact current ending from agent.read {job}.", path: "ending")
            }
            let saved = try judge(job, .accepted, turn: turn, evidence: turn.invocationID ?? turn.id)
            var receipt: [String: JSONValue] = ["status": .string("recorded"), "judgment": .string("accepted"),
                                                "ending": .string(ending), "effects": .string("occurred")]
            if let send = saved.send, let owner = saved.commission.session, owner == turn.verifiedSessionID {
                let target = switch send {
                case .codex(let thread, _): "codex.queue with agent \(saved.agent) and thread \(thread)"
                case .claude(let session, _, _, _): "claude.send with session \(session)"
                }
                receipt["detail"] = .string("Ending closed. Only for a separately requested message, use \(target) without continue.")
            }
            return .object(receipt)
        } catch { return AgentJobs.refused("not_accepted", error.localizedDescription, path: "ending") }
    }

    func continuing(_ value: JSONValue?, contact: String, session: String?, desk: String?, turn: Turn) throws -> AgentJob? {
        guard let value, value != .null else { return nil }
        guard let id = value.nonblankString, AgentJob.isID(id) else { throw JobRefusal("Use the exact prior job id for continue.") }
        let prior: AgentJob
        do { prior = try job(id) }
        catch { throw JobRefusal("Could not read the prior commission. Nothing was sent. " + error.localizedDescription) }
        let previousSession = prior.send?.session ?? prior.codexThread ?? prior.session
        guard !prior.isOwn, prior.contact == contact, prior.state.isTerminal, prior.judgment == nil, prior.permitsJudgment(turn),
              (try? DataRootLife.isCurrent(prior.lifeID, in: turn.dataRoot)) == true,
              session == nil || session == previousSession, desk == nil || desk == prior.desk else {
            throw JobRefusal("Continue needs that worker's unjudged ending and the same commission. Nothing was sent.")
        }
        return prior
    }

    func continued(_ prior: AgentJob?, by job: AgentJob, turn: Turn) -> String? {
        guard let prior else { return nil }
        do { try judge(prior, .continued, turn: turn, evidence: job.id); return nil }
        catch {
            AgentJobs.owe(prior.id, "record continuation by " + job.id, error, store: self, dataRoot: turn.dataRoot)
            return "The follow-up went ahead, but its prior judgment was not confirmed. Do not resend. " + error.localizedDescription
        }
    }

    func deskJudgment(_ ops: [DeskOp], started: Date, turn: Turn) -> String? {
        guard turn.personAct == nil, turn.doorPreview == nil else { return nil }
        do {
            let rows = try jobs()
            for op in ops {
                let choice: AgentJob.Judgment.Choice
                switch op.body {
                case .closeItem: choice = .released
                case .setStatus(let status, _, let waiting, _, let assignee, _):
                    if status.isTerminal { choice = .released }
                    else if waiting == "owner" || assignee == "owner" && waiting == nil { choice = .handedToUser }
                    else { continue }
                default: continue
                }
                let matching = rows.filter {
                    $0.desk == op.handle && $0.state.isTerminal && $0.judgment == nil && $0.permitsJudgment(turn)
                        && ($0.endedAt ?? $0.updatedAt) <= started
                }
                if matching.count > 1 { return "Several returns share this Desk item. No judgment inferred for them." }
                guard let job = matching.first else { continue }
                try judge(job, choice, turn: turn, evidence: op.opId)
            }
            return nil
        } catch {
            return "Desk changed. Linked judgment unconfirmed. Read the return before acting. " + error.localizedDescription
        }
    }
}
