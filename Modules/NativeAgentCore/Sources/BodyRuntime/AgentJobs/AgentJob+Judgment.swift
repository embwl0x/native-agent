import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MindCore
import DeskCore
// Blueprint: | `AgentJob+Judgment.swift` | Accept, let go or continue one exact ending of one attempt without changing its delivery, and bind a commission to one Desk item |

extension DeskState {
    func commissionItem(_ value: String) -> DeskItem? {
        let ref = Self.reference(value)
        guard !ref.isEmpty else { return nil }
        let matches = items.filter { $0.handle == ref || $0.alias == ref }
        return matches.count == 1 ? matches.first : nil
    }

    func handle(of job: AgentJob) -> String? { job.desk.map { commissionItem($0)?.handle ?? $0 } }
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
        var basis: String? = nil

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

    mutating func judge(_ choice: Judgment.Choice, once: String, session: String?, evidence: String, steering: [String], basis: String? = nil) throws {
        guard state.isTerminal, returnOnce == once, judgment == nil else {
            throw AgentJobStore.Failure(message: "This ending changed or was already judged. Read the current job before deciding.")
        }
        let digest = report.map { $0.whole ?? SHA256Hex.of(utf8: $0.text) }
        let decision = Judgment(ending: once, choice: choice, session: session, at: Date(), evidence: evidence, steering: steering, report: digest, basis: basis)
        judgments = (judgments ?? []) + [decision]
        if state == .delivered { say(.detail, ended) }
    }

    func permitsJudgment(_ turn: Turn) -> Bool {
        guard turn.doorPreview == nil, turn.personAct == nil else { return false }
        if turn.originPrincipal.hasPrefix("agent:") || turn.untrustedSteering || turn.workingHelper != nil || PeerDataTaint.attestedPeerID(turn: turn) != nil
            || turn.verifiedSessionID.map(Self.isID) == true {
            return WorkConversation.gave(self, in: turn.verifiedSessionID)
        }
        return true
    }
}

extension AgentJobStore {
    static func commissionDesk(_ value: String?, root: URL) async throws -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let state: DeskState
        do { state = try await DeskStore(dataRoot: root).liveState() }
        catch {
            throw JobRefusal("The Desk could not be read, so \(raw) was not linked: \(error.localizedDescription). Nothing was started. "
                + "Leave desk out to start the work unlinked.")
        }
        guard let item = state.commissionItem(raw) else {
            throw JobRefusal("\(raw) names no single Desk item. Nothing was started. Pass the item's own number from the Desk, "
                + "or leave desk out to start the work unlinked.")
        }
        return item.handle
    }

    @discardableResult
    func judge(_ job: AgentJob, _ choice: AgentJob.Judgment.Choice, turn: Turn, evidence: String, basis: String? = nil) throws -> AgentJob {
        guard job.permitsJudgment(turn) else { throw Failure(message: "This conversation cannot judge that ending.") }
        let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        let steering = turn.steeringStamp()
        let saved = try update(job.id) {
            guard try DataRootLife.isCurrent($0.lifeID, in: root) else { throw Failure(message: "That job belongs to a previous life.") }
            guard $0.attempt?.id == job.attempt?.id else { throw Failure(message: "This job moved to another attempt. Read it before deciding.") }
            try $0.judge(choice, once: job.returnOnce, session: turn.verifiedSessionID, evidence: evidence, steering: steering, basis: basis)
        }
        saved.judgments?.last?.record(root: root)
        return saved
    }

    func decide(_ choice: AgentJob.Judgment.Choice, ending: String, attempt: String?, turn: Turn, basis: String? = nil) throws -> JSONValue {
        do {
            guard let job = try jobs().first(where: { ending == "job:" + $0.id || ending.hasPrefix("job:" + $0.id + ":") }) else {
                return AgentJobs.refused("unknown_ending", "Use the exact current ending from agent.read {job}.", path: "ending")
            }
            guard job.permitsJudgment(turn) else {
                return AgentJobs.refused("held_elsewhere", "Another conversation gave that job, so its ending is judged there. Nothing was \(choice.rawValue).", path: "ending")
            }
            guard job.state.isTerminal, job.returnOnce == ending, job.judgment == nil, attempt == nil || attempt == job.attempt?.id else {
                let why = job.returnOnce == ending ? job.judgment.map { "That ending was already judged: \($0)." } : nil
                return try AgentJobs.untouched(job, why ?? "That is not the ending this job stands on now. Nothing was \(choice.rawValue).",
                    turn: turn, dataRoot: fileURL.deletingLastPathComponent().deletingLastPathComponent())
            }
            let saved = try judge(job, choice, turn: turn, evidence: turn.invocationID ?? turn.id,
                                  basis: try basis.map { try ProviderToolResultPage.redactedText($0) })
            saved.observed(by: turn)
            var ruling = JobRuling(job: job.id, ending: ending, judgment: choice.rawValue)
            if choice == .accepted, let send = saved.send, let owner = saved.commission.session, owner == turn.verifiedSessionID {
                let target = switch send {
                case .codex(let thread): "codex.queue with agent \(saved.agent) and thread \(thread)"
                case .claude(let session, _): "claude.send with session \(session)"
                }
                ruling.detail = "Ending closed. Only for a separately requested message, use \(target) without continue."
            }
            return try ruling.answer(status: "recorded", ["effects": .string("occurred")])
        } catch { return AgentJobs.refused("not_recorded", error.localizedDescription, path: "ending") }
    }

    func pinningAttempt(_ action: AppAction, _ args: [String: JSONValue]) throws -> [String: JSONValue] {
        guard ["agent_job", "codex_sessions", "claude_sessions"].contains(action.tool), args["attempt"]?.nonblankString == nil,
              let id = args["continue"]?.nonblankString, let seen = try jobs().first(where: { $0.id == id })?.attempt?.id else { return args }
        return args.merging(["attempt": .string(seen)]) { $1 }
    }

    func continuing(_ value: JSONValue?, attempt: JSONValue?, contact: String, session: String?, desk: String?, turn: Turn) throws -> AgentJob? {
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
        guard !prior.stopStands else { throw JobRefusal("The user stopped \(id), and it stays stopped. Nothing was sent.") }
        if let attempt = attempt?.nonblankString, attempt != prior.attempt?.id {
            throw JobRefusal("\(id) moved to another attempt since you read it. Read it before continuing. Nothing was sent.")
        }
        return prior
    }

    func deskJudgment(_ ops: [DeskOp], started: Date, turn: Turn) async -> String? {
        guard turn.personAct == nil, turn.doorPreview == nil else { return nil }
        do {
            let rows = try jobs().filter { $0.desk != nil && $0.state.isTerminal && $0.judgment == nil }
            guard !rows.isEmpty else { return nil }
            let desk = try await DeskStore(dataRoot: turn.dataRoot).liveState()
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
                    desk.handle(of: $0) == op.handle && $0.state.isTerminal && $0.judgment == nil && $0.permitsJudgment(turn)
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
