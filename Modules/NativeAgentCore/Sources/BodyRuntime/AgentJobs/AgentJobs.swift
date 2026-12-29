import SenseCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `AgentJobs.swift` | Commission and read durable jobs and live sends; show own-line actions in the reader's scope |

public enum AgentJobs {
    static let briefLimit = 32_000
    static let reportLimit = 16_000


    public static func commission(_ input: [String: JSONValue], session: String?, surface: String, ceiling: DrivenAgentLaunchPermission,
                                  limits: (peers: [String], elevated: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling), origin: SecurityOriginContext? = nil,
                                  verified: String? = nil, turn: Turn? = nil, service: AgentJobService, register: @escaping AgentJobRegistrar) async throws -> JSONValue {
        let dataRoot = service.dataRoot
        let to = (input["agent"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let brief = (input["brief"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !to.isEmpty else { return refused("invalid_args", "Pass agent: the contact who takes the job. Nothing was sent.", path: "agent") }
        guard !brief.isEmpty, brief.count <= briefLimit else {
            return refused("invalid_args", "Pass brief: the job in your words, at most \(briefLimit) characters. Nothing was sent.", path: "brief")
        }
        let destination: Projects.Destination?
        do { destination = try Projects.Destination.read(input["destination"]) }
        catch { return refused("invalid_args", error.localizedDescription, path: "destination") }
        let codexThread: String?
        if let value = input["codex_thread"] {
            guard to.lowercased() != AgentJob.own, let thread = SessionStory.identifier(value) else {
                return refused("invalid_thread", "Use a Codex contact and the full UUID from codex.sessions.", path: "codex_thread")
            }
            codexThread = thread
        } else { codexThread = nil }
        if to.lowercased() == AgentJob.own, let given = input["continue"], given != .null {
            return try await carryOn(input, brief: brief, verified: verified, surface: surface, turn: turn, limits: limits, service: service, register: register)
        }
        if to.lowercased() == AgentJob.own {
            return try await line(input, destination: destination, brief: brief, session: session, verified: verified, surface: surface, turn: turn, limits: limits,
                              service: service, register: register)
        }
        for key in lineOnly where input[key] != nil && input[key] != .null {
            return refused("invalid_args", "\(key) shapes a line of your own (agent self); another agent brings its own. Nothing was sent.", path: key)
        }
        let peers: [AgentPeerContact]
        do { peers = try AgentPeerStore(dataRoot: dataRoot).list() }
        catch { return failed("Your contacts could not be read: \(error.localizedDescription). Nothing was sent.", effects: "none") }
        let named = contacts(to, in: peers)
        guard named.count == 1, let peer = named.first else {
            let who = named.isEmpty ? "No contact is called \(to)." : "More than one contact answers to \(to)."
            let all = peers.map { "\($0.name) (peer:\($0.id))" }.joined(separator: ", ")
            return refused(named.isEmpty ? "unknown_contact" : "ambiguous_contact", who + " Your contacts: " + all + ". Nothing was sent.", path: "agent")
        }
        let runner = service.runner(for: peer)
        if codexThread != nil, !(runner is CodexJobDoor && peer.unavailableAt == nil) {
            return refused("not_codex", "That contact cannot resume a Codex session. Check agent.contacts.", path: "agent")
        }
        let place: AgentJob.Place?
        switch await Self.place(input["where"], dataRoot: dataRoot) {
        case .success(let found): place = found
        case .failure(let refusal): return refused("invalid_where", refusal.message, path: "where")
        }
        var envelope: AgentJob.Envelope
        switch self.envelope(input["reach"], place: place, ceiling: ceiling, fileAccess: limits.fileAccess) {
        case .success(let found): envelope = found
        case .failure(let refusal): return refused("outside_posture", refusal.message, path: "reach")
        }
        let done: AgentJob.Done?
        switch self.done(input["done"], place: place) {
        case .success(let found): done = found
        case .failure(let refusal): return refused("invalid_done", refusal.message, path: "done")
        }
        let desk: String?
        do { desk = try await AgentJobStore.commissionDesk(input["desk"]?.stringValue, root: dataRoot) }
        catch { return refused("desk_not_linked", error.localizedDescription, path: "desk") }
        let prior: AgentJob?
        do {
            if let value = input["continue"], value != .null {
                guard let turn else { throw JobRefusal("Continuing another agent's work needs the commissioning turn.") }
                prior = try service.store.continuing(value, attempt: input["attempt"], contact: peer.id, session: codexThread, desk: desk, turn: turn)
            } else { prior = nil }
        } catch { return refused("not_continued", error.localizedDescription, path: "continue") }
        let life: String
        do { life = try DataRootLife.current(in: dataRoot) }
        catch { return failed("This data root's life could not be read: \(error.localizedDescription). Nothing was sent.", effects: "none") }
        let id = "job-" + UUID().uuidString.lowercased()
        var worktree: AgentJob.Worktree?
        if let place, place.kind == .repo {
            switch await cut(id, repo: place.path, dataRoot: dataRoot) {
            case .success(let made): worktree = made; envelope.folder = made.path
            case .failure(let refusal): return refused("no_worktree", refusal.message, path: "where")
            }
        }
        let job = contactJob(id: id, life: life, peer: peer, brief: brief, limits: limits,
            commission: .init(session: session, surface: surface, origin: origin, turn: turn?.id, ownWork: turn?.ownWork,
                reply: Happening.replyAddress(turn?.replyRoute?.stringFields, surface: surface)), envelope: envelope,
            place: place, worktree: worktree, done: done, desk: desk ?? prior?.desk, codexThread: codexThread,
            destination: destination ?? prior?.destination, follows: turn.flatMap { turn in prior.map { following($0, turn: turn) } }, attempt: .init(words: brief))
        let store = service.store
        do { try await store.insert(job) }
        catch {
            var words = "The job could not be kept: \(error.localizedDescription). Nothing was sent."
            if worktree != nil, let place {
                let left = await uncut(id, repo: place.path, dataRoot: dataRoot)
                words += " " + left
            }
            return failed(words, effects: "none", remedy: (error as? ToolFailureError)?.remedy())
        }
        let elevated = limits.elevated
        if let problem = await begin(job.id, dataRoot: dataRoot, fresh: true, register: register, {
            try await runner.start(Self.start(job, peer: peer, dataRoot: dataRoot, elevated: elevated))
        }) {
            var words = problem.localizedDescription
            if let held = try? store.job(job.id) {
                return failed("\(peer.name)'s job did not start: \(words) " + (held.attempt?.sent == nil ? "Nothing was sent." : uncertainStart),
                              effects: held.attempt?.sent == nil ? "none" : "unknown", job: job.id)
            }
            if !["Nothing was sent.", "Nothing ran.", "No message sent."].contains(where: words.hasSuffix) { words += " Nothing was sent." }
            if worktree != nil, let place {
                let left = await uncut(id, repo: place.path, dataRoot: dataRoot)
                words += " " + left
            }
            return .object(["status": .string("refused"), "reason": .string("no_job_door"), "effects": .string("none"), "sent": .bool(false),
                "agent": .string(job.agent), "name": .string(peer.name), "detail": .string(words)])
        }
        turn?.openedJob(job.id)
        let current = try store.job(job.id)
        var entry = view(current, jobs: nil, dataRoot: dataRoot, reading: turn)
        entry.messageFacts = current.messageFacts
        if let prior {
            prior.observed(by: turn)
            entry.continues = prior.returnOnce
            entry.cameAlong = startsFresh(job) ? """
                \(peer.name) starts in a fresh session. With your brief went what it was asked before, how that ended and an excerpt of its answer; \
                that session's conversation did not. words_sent in agent.read is exactly what it was given.
                """ : "This is a new turn in the same chat, which holds what was said there before."
        }
        var receipt: [String: JSONValue] = ["completed": .bool(current.state.isTerminal)]
        if codexThread != nil {
            entry.detail = "Codex must open this chat. The result returns automatically."
            return try entry.answer(status: "accepted", receipt)
        }
        if runner is A2AJobDoor, current.messageStanding?.heard == true { receipt["sent"] = .bool(true) }
        let helper = (try? SessionConversation.checkedIsHelper(session, dataRoot: dataRoot, includingArchived: true)) == true
        entry.detail = current.messageWord + ". The result returns " + (helper ? "to my thoughts." : "here automatically.")
        return try entry.answer(status: "accepted", receipt)
    }

    private static func contactJob(id: String, life: String, peer: AgentPeerContact, brief: String,
                                   limits: (peers: [String], elevated: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling),
                                   commission: AgentJob.Commission, envelope: AgentJob.Envelope,
                                   place: AgentJob.Place? = nil, worktree: AgentJob.Worktree? = nil, done: AgentJob.Done? = nil,
                                   desk: String? = nil, codexThread: String? = nil, send: AgentJob.Send? = nil,
                                   destination: Projects.Destination?, follows: AgentJob.Follows? = nil, attempt: AgentJob.Attempt) -> AgentJob {
        let now = Date()
        let steering = Array(Set(limits.peers + limits.elevated)).sorted()
        return AgentJob(id: id, lifeID: life, contact: peer.id, name: peer.name, brief: brief,
            peers: steering.isEmpty ? nil : steering, fileAccess: limits.fileAccess, place: place, worktree: worktree,
            envelope: envelope, done: done, desk: desk?.isEmpty == false ? desk : nil, state: .working, deliverables: [],
            commission: commission, startedAt: now, updatedAt: now, codexThread: codexThread, send: send, follows: follows, attempt: attempt, destination: destination)
    }

    private static func following(_ prior: AgentJob, turn: Turn) -> AgentJob.Follows {
        .init(job: prior.id, ending: prior.returnOnce, session: turn.verifiedSessionID, steering: turn.steeringStamp(),
              attempt: prior.attempt?.id, turn: prior.codexTurn)
    }

    struct SendTerms: Sendable {
        let desk: String?
        let done: AgentJob.Done?
        let destination: Projects.Destination?

        init(_ input: [String: JSONValue], root: URL) async throws {
            destination = try Projects.Destination.read(input["destination"])
            if let given = input["desk"], given.nonblankString == nil {
                throw JobRefusal("Name one Desk item or omit desk. I sent nothing.")
            }
            desk = try await AgentJobStore.commissionDesk(input["desk"]?.stringValue, root: root)
            if let value = input["done"], value != .null {
                guard let check = try? AgentJobs.done(value, place: nil).get(),
                      let path = check.file ?? check.inFile, (path as NSString).expandingTildeInPath.hasPrefix("/") else {
                    throw JobRefusal("Use done:{file} or {grep,in} with an absolute path and a valid pattern. I sent nothing.")
                }
                done = check
            } else { done = nil }
        }
    }

    static func beginSend(_ send: AgentJob.Send, id: String, peer: AgentPeerContact, text: String, turn: Turn, prior: AgentJob?,
                          terms: SendTerms, commission: AgentJob.Commission, root: URL, checkout: String? = nil, relay: AgentJob.RelayReturn? = nil) async throws -> AgentJob {
        let steering = PeerDataTaint.carried(turn: turn, surface: commission.surface)
        do {
            var job = try contactJob(id: "job-" + UUID().uuidString.lowercased(), life: DataRootLife.current(in: root),
                peer: peer, brief: ProviderToolResultPage.redactedText(text),
                limits: (steering.sources, steering.elevated, turn.fileAccessCeiling), commission: commission,
                envelope: .init(writes: false, network: false, folder: nil), done: terms.done, desk: terms.desk ?? prior?.desk, send: send,
                destination: terms.destination ?? prior?.destination, follows: prior.map { following($0, turn: turn) }, attempt: .init(words: text, id: id))
            job.commission.reply = Happening.replyAddress(turn.replyRoute?.stringFields, surface: commission.surface)
            job.checkout = checkout
            job.attempt?.relay = relay
            try await AgentJobStore(dataRoot: root).insert(job)
            return job
        } catch { throw JobRefusal("The send job could not be kept. Nothing was sent. " + error.localizedDescription) }
    }

    static func sent(_ job: AgentJob, prior: AgentJob?, accepted: Bool, turn: Turn, root: URL) -> JobEntry {
        turn.openedJob(job.id)
        var entry = JobEntry(named: job, state: job.progressState)
        entry.messageFacts = job.messageFacts
        entry.destination = job.destination
        entry.desk = job.desk
        entry.done = job.done
        guard let prior else { return entry }
        entry.continues = prior.returnOnce
        if accepted, !follow(job.id, store: AgentJobStore(dataRoot: root), dataRoot: root) {
            entry.judgmentGap = "The follow-up went ahead, but its prior judgment was not confirmed. Do not resend."
        }
        return entry
    }

    static func line(_ input: [String: JSONValue], destination: Projects.Destination?, brief: String, session: String?, verified: String?, surface: String, turn: Turn?,
                     limits: (peers: [String], elevated: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling), service: AgentJobService,
                     register: @escaping AgentJobRegistrar) async throws -> JSONValue {
        let dataRoot = service.dataRoot
        for key in ["where", "reach"] where input[key] != nil && input[key] != .null {
            return refused("invalid_args", "Your own line works with your own hands under your Trust; \(key) bounds another agent. Nothing was started.",
                path: key)
        }
        if input["done"]?.objectValue?["command"] != nil {
            return refused("invalid_done",
                "A command check runs in another agent's folder; check your own line with {file} or {grep, in}. Nothing was started.", path: "done")
        }
        let done: AgentJob.Done?
        switch self.done(input["done"], place: nil) {
        case .success(let found): done = found
        case .failure(let refusal): return refused("invalid_done", refusal.message, path: "done")
        }
        let shape: Shape
        do throws(ShapeRefusal) {
            shape = try await self.shape(input, verified: verified, steered: !PeerTrust.ownerTrustsAll(limits.peers + limits.elevated, dataRoot: dataRoot), dataRoot: dataRoot)
        } catch { return refused(error.reason, error.detail, path: error.path) }
        let runner = service.ownLine
        let life: String
        do { life = try DataRootLife.current(in: dataRoot) }
        catch { return failed("This data root's life could not be read: \(error.localizedDescription). Nothing was started.", effects: "none") }
        let desk: String?
        do { desk = try await AgentJobStore.commissionDesk(input["desk"]?.stringValue, root: dataRoot) }
        catch { return refused("desk_not_linked", error.localizedDescription, path: "desk") }
        let now = Date()
        let peers = Array(Set(limits.peers + limits.elevated)).sorted()
        var made = AgentJob(id: "job-" + UUID().uuidString.lowercased(), lifeID: life, contact: AgentJob.own, name: "your line", brief: brief,
            instructions: shape.instructions, peers: peers.isEmpty ? nil : peers, fileAccess: limits.fileAccess,
            place: nil, worktree: nil, envelope: .init(writes: false, network: false, folder: nil), done: done,
            desk: desk?.isEmpty == false ? desk : nil, state: .working, deliverables: [], commission: .init(session: session, surface: surface, turn: turn?.id, ownWork: turn?.ownWork,
                reply: Happening.replyAddress(turn?.replyRoute?.stringFields, surface: surface)),
            startedAt: now, updatedAt: now)
        made.destination = destination
        made.helper = shape.helper
        made.choice = shape.choice
        made.from = shape.from
        made.result = shape.result
        made.attempt = .init(words: brief)
        let job = made
        let store = service.store
        do { try await store.insert(job) }
        catch {
            return failed("The line could not be kept: \(error.localizedDescription). Nothing was started.", effects: "none",
                remedy: (error as? ToolFailureError)?.remedy())
        }
        let elevated = limits.elevated
        if let problem = await begin(job.id, dataRoot: dataRoot, fresh: true, register: register, { try await runner.start(job, elevated: elevated) }) {
            return .object(["status": .string("refused"), "reason": .string("no_line"), "effects": .string("none"), "sent": .bool(false),
                "agent": .string(job.agent), "detail": .string(problem.localizedDescription)])
        }
        turn?.openedJob(job.id)
        var entry = view(job, jobs: nil, dataRoot: dataRoot)
        let who = shape.helper.map { ", as \($0.name)" } ?? (shape.instructions == nil ? "" : ", as the one your instructions write")
        let thoughts = (try? SessionConversation.checkedIsHelper(session, dataRoot: dataRoot, includingArchived: true)) == true
        entry.detail = thoughts ? """
            My line started in \(job.id)\(who). The result goes to my thoughts. Use await_with to wait here.
            """ : """
            My line started in \(job.id)\(who). The result returns here unless I keep it whole in an unsteered wait here. Use await_with.
            """
        return try entry.answer(status: "accepted", ["sent": .bool(true), "completed": .bool(false)])
    }

    static func contacts(_ name: String, in peers: [AgentPeerContact]) -> [AgentPeerContact] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return peers.filter { $0.isCalled(name) }
    }

    static func start(_ job: AgentJob, peer: AgentPeerContact, dataRoot: URL, elevated: [String] = []) async throws -> JobStart {
        if let folder = job.envelope.folder {
            let checked = await place(.string(folder), dataRoot: dataRoot)
            _ = try checked.get()
        }
        let access = job.fileAccess ?? .init()
        guard access.invalidMode == nil, !access.noPathfulReads else {
            throw JobRefusal("The commissioning turn's fileAccess does not allow a job to read files. Nothing ran.")
        }
        let kept = try AgentJobStore(dataRoot: dataRoot).update(job.id) { if access.readOnly { $0.envelope.writes = false } }
        return JobStart(job: kept.id, contact: peer, folder: kept.envelope.folder.map { URL(fileURLWithPath: $0, isDirectory: true) },
                        envelope: kept.envelope, elevated: elevated, session: kept.session, codexThread: kept.codexThread, expects: kept.follows?.turn,
                        startedAt: kept.startedAt, commission: kept.commission, attempt: JobAttempt(kept, dataRoot: dataRoot))
    }

    static func refused(_ reason: String, _ detail: String, path: String) -> JSONValue {
        .object(["status": .string("refused"), "reason": .string(reason), "effects": .string("none"), "sent": .bool(false),
                 "argument_path": .string(path), "detail": .string(detail)])
    }

    static func failed(_ detail: String, effects: String, job: String? = nil, remedy: JSONValue? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["status": .string("failed"), "effects": .string(effects), "detail": .string(detail)]
        if let job { fields["job"] = .string(job) }
        if let remedy, remedy != .null { fields["remedy"] = remedy }
        return .object(fields)
    }
}
