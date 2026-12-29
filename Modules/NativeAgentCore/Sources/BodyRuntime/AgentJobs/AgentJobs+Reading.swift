import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MindCore
// Blueprint: | `AgentJobs+Reading.swift` | Read, look again at or stop a job by the attempt that was seen, and the one reading of a job the agent gets, with its choices |

extension AgentJob {
    func namesReading(_ address: String) -> Bool {
        let prefix = Happening.id(once: "")
        let key = address.hasPrefix(prefix) ? String(address.dropFirst(prefix.count)) : address
        if key == id || key == "job:" + id || key == returnOnce || request?.id == key || codexQueue?.id == key { return true }
        if earlier?.contains(where: { $0.ending == key || $0.attempt == key }) == true { return true }
        guard let attempt else { return false }
        if attempt.id == key || attempt.called == key { return true }
        guard let relay = attempt.relay else { return false }
        if key.count >= 10, relay.question.hasPrefix(key) || relay.report.hasPrefix(key) { return true }
        return relay.asked?.request == key || relay.asked?.inReplyTo == key || relay.reported?.request == key || relay.lastRelay == key
            || relay.answered?.contains { $0.request == key || $0.inReplyTo == key } == true
    }

    func observed(by turn: Turn?) {
        if state.isTerminal { turn?.endedJob(id) }
    }
}

extension AgentJobs {
    static func namedJob(_ id: String, agent: String?, in jobs: [AgentJob], tool: String, audience: AgentScreen.WorkAudience, dataRoot: URL) throws -> AgentJob {
        let matches = try jobs.filter { job in
            if job.id == id { return true }
            guard tool == "agent_read" else { return false }
            if job.namesReading(id) { return true }
            let short = AgentJob.shortName(job.id)
            if short == id || "job:" + short == id { return audience.allows(job.commission.session) }
            let once = id.hasPrefix(Happening.id(once: "")) ? id : Happening.id(once: id)
            let subject = "job:" + job.id
            guard once.hasPrefix(Happening.id(once: subject + ":")) else { return false }
            return try ExperienceStore.at(dataRoot).recordedExperience(once)?.happening?.subject == subject
        }
        if matches.count > 1 {
            let choices = matches.map(\.id).sorted().joined(separator: ", ")
            throw ToolFailureError("Which job? Use one of \(choices).", effects: .none)
        }
        guard let job = matches.first else {
            let short = id.hasPrefix("job:") ? String(id.dropFirst(4)) : id
            if tool == "agent_read", audience.limited, short.hasPrefix("job-"), AgentJob.shortName(short) == short {
                throw ToolFailureError("No job given in this conversation starts with \(short). A job given in another one opens here by its whole id. Nothing was read.",
                    effects: .none)
            }
            throw ToolFailureError("No job is called \(id). Nothing was \(tool == "agent_cancel" ? "stopped" : "read").", effects: .none)
        }
        if let agent {
            let peers = try job.isOwn ? [] : AgentPeerStore(dataRoot: dataRoot).list()
            let own = agent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == AgentJob.own
            let named = own ? [AgentJob.own] : contacts(agent, in: peers).map(\.id)
            guard named == [job.contact] else {
                throw ToolFailureError("\(id) was given to \(job.name) (\(job.agent)), not \(agent). Nothing was "
                    + (tool == "agent_cancel" ? "stopped." : "read."), effects: .none)
            }
        }
        return job
    }

    static func answer(tool: String, id: String, agent: String?, attempt: String? = nil, cursor: String? = nil,
                       destination: Projects.Destination?, surface: String, turn: Turn, audience: AgentScreen.WorkAudience, dataRoot: URL) async throws -> JSONValue {
        let store = AgentJobStore(dataRoot: dataRoot)
        let jobs = try store.jobs()
        let job = try namedJob(id, agent: agent, in: jobs, tool: tool, audience: audience, dataRoot: dataRoot)
        guard tool == "agent_cancel" else {
            if let cursor {
                guard attempt == nil, destination == nil, let held = job.attempt,
                      let finding = held.background?.findings?.first(where: { commandCursor(held.id, $0.key) == cursor })?.value,
                      finding.isCommand else {
                    throw ToolFailureError("Use a current background read_with from agent.read {job} on its own.", effects: .none)
                }
                var entry = JobEntry(named: job)
                let untrusted = markSource(job, reading: turn, dataRoot: dataRoot)
                var row = readReport(finding.report, job: job, untrusted: untrusted, turn: turn, whole: true, dataRoot: dataRoot)
                row.exitCode = finding.exitCode
                row.outcome = finding.ending
                entry.background = [row]
                entry.attempt = held.id
                entry.untrustedRemoteData = row.untrustedRemoteData
                return try entry.answer(status: "read")
            }
            var job = job, found: String?
            if let attempt, turn.doorPreview == nil {
                if attempt != job.attempt?.id { found = "This job is on another attempt now than the one you named. This is how it stands." }
                else if !acts(job, dataRoot: dataRoot).contains(where: { $0.kind == .look }) { found = job.state.isTerminal ? "Its ending is already recorded." : "Still waiting for its result." }
                else if id != job.id { found = "Use the full job id to check the ending again." }
                else { (job, found) = try await lookAgain(job, turn: turn, dataRoot: dataRoot) }
            }
            var entry = view(job, jobs: .success(jobs), dataRoot: dataRoot, reading: turn, whole: true)
            entry.lookedAgain = found
            await spent(job, reading: turn, into: &entry, dataRoot: dataRoot)
            if let target = destination ?? job.destination, turn.doorPreview == nil {
                entry.landing = try await Projects.landing(target, job: job, root: dataRoot, turn: turn, surface: surface)
                if destination == nil || destination == job.destination { entry.destination = nil }
                entry.untrustedRemoteData = true
            }
            let answer = try entry.answer(status: "read")
            job.observed(by: turn)
            return entry.landing == nil ? answer : TurnTraceRedactor.redactValue(answer)
        }
        return try await stop(job, attempt: attempt, turn: turn, store: store, dataRoot: dataRoot)
    }

    static func untouched(_ job: AgentJob, _ why: String, turn: Turn, dataRoot: URL) throws -> JSONValue {
        var entry = view(job, jobs: nil, dataRoot: dataRoot, reading: turn)
        entry.why = why
        let answer = try entry.answer(status: "unchanged", ["effects": .string("none")])
        job.observed(by: turn)
        return answer
    }

    static func whose(_ job: AgentJob, into entry: inout JobEntry, dataRoot: URL) {
        let sources = job.steering, untrusted = MemoryDataProvenance.steering(sources, dataRoot: dataRoot)
        if !sources.isEmpty {
            entry.steeredBy = untrusted
            entry.steeredByTrusted = sources.filter { !untrusted.contains($0) }
        }
        guard let session = job.commission.session?.trimmedNonEmpty else { return }
        var asked = JobEntry.AskedIn(sessionID: session)
        do { asked.name = try SessionConversation.checkedRow(session, dataRoot: dataRoot)?["title"]?.nonblankString }
        catch { asked.nameUnavailable = "The conversations could not be read: \(error.localizedDescription)" }
        entry.askedIn = asked
    }

    private static func markSource(_ job: AgentJob, reading turn: Turn?, dataRoot: URL) -> Bool {
        let untrusted = !job.isOwn && !PeerTrust.ownerTrusts(job.agent, dataRoot: dataRoot)
        if untrusted { turn?.peerSteering?.mark(dataRoot: dataRoot, peer: job.agent) }
        return untrusted
    }

    static func view(_ job: AgentJob, jobs: Result<[AgentJob], Error>?, dataRoot: URL, reading turn: Turn? = nil, whole: Bool = false) -> JobEntry {
        let shows = [AgentJob.Words.note, .title, .subject, .detail].filter(job.isTheirs)
        let readsPeer = job.attempt?.background?.findings != nil || job.report != nil || job.attempt?.relay?.other != nil || !shows.isEmpty || job.check?.fromJobFolder == true
        let untrusted = markSource(job, reading: readsPeer ? turn : nil, dataRoot: dataRoot)
        func words(_ text: String) -> JobEntry.Words { .init(by: job.agent, text: text, untrustedRemoteData: untrusted) }
        var entry = JobEntry(named: job, state: job.progressState)
        if whole { entry.messageFacts = job.messageFacts }
        describeWork(job, into: &entry, turn: turn, whole: whole, dataRoot: dataRoot)
        if let wait = job.codexWait, job.following == nil {
            entry.progress = job.progressNote ?? wait.label
        } else if job.following == nil, let note = job.note, !job.state.isTerminal, job.send == nil || job.request == nil {
            if shows.contains(.note) { entry.agentNote = words(note) } else { entry.workingNote = note }
        }
        if let request = job.request {
            var needs = JobEntry.Needs(id: request.id, title: request.title, subject: request.subject, from: job.asks?.rawValue,
                                       how: request.how, card: request.card)
            if shows.contains(.title) || shows.contains(.subject) { needs.untrustedRemoteData = true }
            if job.isContinuing { needs.answered = "The user answered it, and that answer is carrying this same work on now." }
            entry.needs = needs
        }
        if !job.deliverables.isEmpty {
            let madeBy = job.provenance.madeBy
            entry.deliverables = job.deliverables.map { item in
                .init(path: item.path, piece: item.ref.map { .init(ref: $0, version: item.version, madeBy: madeBy) },
                      notRegistered: item.refusal)
            }
        }
        func reading(_ report: AgentJob.Report) -> JobEntry.Report {
            readReport(report, job: job, untrusted: untrusted, turn: turn, whole: whole, dataRoot: dataRoot)
        }
        if job.state.isTerminal { entry.helpers = job.helperSummary }
        if whole, let attempt = job.attempt, let results = attempt.background?.results, !results.isEmpty {
            entry.background = results.map { key, finding in
                var row = readReport(finding.report, job: job, untrusted: untrusted, turn: turn, whole: !finding.isCommand, dataRoot: dataRoot)
                if let thread = finding.thread {
                    row.by = "codex:" + thread
                    row.helper = finding.name
                    row.thread = thread
                    row.turn = job.attempt?.background?.reportingTurns?[thread]
                    row.outcome = finding.outcome
                    if row.text.isEmpty, row.detail == nil { row.detail = "No report recorded." }
                } else if !finding.isCommand {
                    row.outcome = finding.ending
                } else {
                    let line = String(row.text.prefix(240).prefix { !$0.isNewline })
                    row.truncated = row.truncated || row.text != line
                    row.text = line
                    row.outcome = finding.ending
                    row.readWith = ActionCall(action: "agent.read", args: ["job": .string(job.id), "cursor": .string(commandCursor(attempt.id, key))])
                }
                row.exitCode = finding.exitCode
                return row
            }
        }
        if let relay = job.attempt?.relay {
            if relay.reported != nil {
                entry.reportedVia = relay.otherSource == "agent_message" ? "transcript" : "agent_message"
            }
            if relay.reported != nil || relay.asked != nil { entry.transcript = relay.transcript }
            if let other = relay.other {
                var second = reading(other)
                second.detail = [relay.otherSource, second.detail].compactMap { $0 }.joined(separator: " · ")
                entry.otherReport = second
            }
        }
        if let report = job.report {
            entry.report = reading(report)
            entry.value = report.value
            if report.valueInReport == true { entry.valueInReport = longValue(job) }
            entry.valueError = report.valueError
        } else if job.result != nil, job.state.isTerminal {
            entry.valueError = "The line ended with no answer, so it has no value."
        }
        entry.check = job.check.map {
            .init(verdict: $0.verdict.rawValue, output: $0.output, at: stamp($0.at), untrustedRemoteData: $0.fromJobFolder ? untrusted : nil)
        }
        entry.endedAt = job.endedAt.map(stamp)
        if let detail = job.detail {
            if shows.contains(.detail) { entry.agentDetail = words(detail) } else { entry.detail = detail }
        }
        if job.stopPending { entry.stop = "asked, not confirmed" }
        entry.stopSent = job.attempt?.stopSent.map { .init(at: stamp($0), answer: job.attempt?.stopAnswer.map(words)) }
        if job.outcomeUnknown { entry.outcome = "unknown" }
        entry.lostSight = job.attempt?.sight.map { .init(why: $0.why.rawValue, lastSeen: $0.seen.map(stamp)) }
        let uncertain = job.uncertain
        if !uncertain.isEmpty { entry.uncertain = uncertain }
        entry.checking = job.checking.map { .init(what: $0.what, startedAt: stamp($0.startedAt)) }
        if let left = job.left, left.count > 0 || left.gap != nil {
            entry.leftInFolder = .init(files: left.files, fileCount: left.count, at: stamp(left.at), gap: left.gap)
        }
        if whole, case .success(let rows)? = jobs {
            history(job, rows: rows, into: &entry, turn: turn, dataRoot: dataRoot, reading: reading)
        }
        entry.readWith = job.readWith
        let ownLineHere = job.isOwn && (turn == nil || (turn?.verifiedSessionID).map {
            WorkConversation.gave(job, in: $0) && job.id != $0 && job.session != $0
        } == true)
        if job.state.isTerminal {
            entry.ending = job.returnOnce
            entry.judgment = job.judgment ?? "not yet judged"
            if ownLineHere, !job.stopStands, (try? DataRootLife.isCurrent(job.lifeID, in: dataRoot)) == true {
                entry.continueWith = ActionCall(action: "agent.job", args: job.naming(["agent": .string(AgentJob.own),
                    "continue": .string(job.id), "brief": .string("<what to do next>")]))
            }
        } else if ownLineHere { entry.awaitWith = awaiting([job.id]) }
        entry.offer(acts(job, dataRoot: dataRoot).filter { act in !act.judges || turn.map(job.permitsJudgment) == true })
        return entry
    }

    private static func stamp(_ date: Date) -> String { NativeTimestampFormat.fractionalZulu(date) }

    private static func describeWork(_ job: AgentJob, into entry: inout JobEntry, turn: Turn?, whole: Bool, dataRoot: URL) {
        entry.brief = job.brief
        entry.kind = job.kind
        entry.startedAt = stamp(job.startedAt)
        whose(job, into: &entry, dataRoot: dataRoot)
        entry.attempt = job.attempt?.id
        entry.judgments = job.judgments?.map { decision in
            if decision.basis != nil {
                for source in decision.steering { turn?.peerSteering?.mark(dataRoot: dataRoot, peer: source) }
            }
            return .init(ending: decision.ending, choice: decision.choice.rawValue, at: stamp(decision.at),
                         evidence: decision.evidence, basis: decision.basis ?? "not recorded")
        }
        if whole { entry.wordsSent = job.attempt?.words }
        (entry.ranAs, entry.helperSince) = ran(job, dataRoot: dataRoot)
        if job.isOwn {
            entry.reach = "your own hands under your Trust"
            entry.sessionID = job.id
            if let helper = job.helper { entry.as = .init(helper: helper.id.uuidString.lowercased(), name: helper.name) }
            else { entry.instructions = job.instructions }
            entry.model = job.choice.map { .init(provider: $0.provider, model: $0.model, reasoningEffort: $0.reasoningEffort) }
            entry.from = job.from.map { .init(sessionID: $0.session, through: $0.boundary) }
            entry.answerShape = job.result
            if let continued = job.continued, let said = job.said { (entry.continued, entry.said) = (continued, said) }
        } else if let send = job.send {
            entry.reach = "The live session's own permissions"
            switch send {
            case .codex(let thread):
                entry.thread = thread
                entry.clientID = job.attempt?.id
                entry.queuedID = job.codexQueue?.id
                if job.codexWait == .queued { entry.pickupBy = job.codexQueue?.pickupBy.map(stamp) }
            case .claude(let session, let boundary):
                entry.session = session
                entry.relay = job.transcriptRelay
                entry.msgID = job.attempt?.called
                entry.relayDelivery = job.relayDelivery?.rawValue
                entry.after = boundary?.marker
            }
        } else { entry.envelope = job.envelope }
        entry.where = job.place.map { .init(kind: $0.kind.rawValue, path: $0.path) }
        entry.done = job.done
        entry.desk = job.desk
        entry.diff = diffView(job)
        entry.destination = job.destination
        if whole, let turn, Presences.shown(to: turn), !turn.fileAccessCeiling.workspace {
            entry.checkout = job.sessionFolder.map { Told($0).text }
            entry.changed = job.attempt?.changed
            if entry.changed != nil { entry.untrustedRemoteData = true }
        }
        if let session = job.session { entry.session = session }
        entry.codexThread = job.codexThread
        entry.codexTurn = job.codexTurn
    }

    private static func commandCursor(_ attempt: String, _ key: String) -> String {
        "command-" + SHA256Hex.of(utf8: attempt + "\0" + key)
    }

    private static func readReport(_ report: AgentJob.Report, job: AgentJob, untrusted: Bool, turn: Turn?,
                                   whole: Bool, dataRoot: URL) -> JobEntry.Report {
        var said = JobEntry.Report(by: job.agent, text: report.text, model: report.model, helper: job.helper?.name, truncated: report.truncated,
                                   partial: report.partial == true ? true : nil, untrustedRemoteData: untrusted || job.send != nil)
        if whole, report.truncated {
            do {
                if let saved = try AgentJobStore(dataRoot: dataRoot).wholeReport(job, report: report) { (said.text, said.truncated) = (saved, false) }
                else if report.text.isEmpty { said.detail = "The answer could not be kept." }
                else { said.detail = "Only the first \(reportLimit) characters were kept." }
            } catch { said.detail = "The whole report could not be read: \(error.localizedDescription)" }
        }
        let sources = job.isOwn ? Array(Set(job.steering + (report.sources ?? []))).sorted() : []
        if !sources.isEmpty {
            for source in sources { turn?.peerSteering?.mark(dataRoot: dataRoot, peer: source) }
            let steering = MemoryDataProvenance.steering(sources, dataRoot: dataRoot)
            said.untrustedRemoteData = !steering.isEmpty
            if !steering.isEmpty { said.steeredBy = steering }
        }
        return said
    }

    private static func history(_ job: AgentJob, rows: [AgentJob], into entry: inout JobEntry, turn: Turn?, dataRoot: URL,
                                reading: (AgentJob.Report) -> JobEntry.Report) {
        if job.isOwn {
            entry.previous = job.earlier?.map { earlier in
                let check = earlier.check.map { JobEntry.Check(verdict: $0.verdict.rawValue, output: $0.output, at: stamp($0.at)) }
                let ruling = job.judgments?.last { $0.ending == earlier.ending }
                return .init(job: job.id, attempt: earlier.attempt, ending: earlier.ending, standing: earlier.standing, brief: earlier.brief,
                             report: earlier.report.map(reading), check: check, judgment: ruling?.choice.rawValue, basis: ruling?.basis)
            }
            if (job.continued ?? 0) > (job.earlier?.count ?? 0) { entry.recordGap = "Earlier attempts were not kept." }
        } else if job.follows != nil {
            var previous: [JobEntry.Previous] = [], seen = Set([job.id]), link = job.follows
            while let prior = link {
                guard seen.insert(prior.job).inserted, let row = rows.first(where: { $0.id == prior.job }),
                      row.contact == job.contact, row.returnOnce == prior.ending, row.state.isTerminal,
                      prior.attempt == nil || row.attempt?.id == prior.attempt else {
                    entry.recordGap = "Earlier ending unavailable: " + prior.ending
                    break
                }
                let earlier = view(row, jobs: nil, dataRoot: dataRoot, reading: turn, whole: true)
                previous.append(.init(job: row.id, attempt: earlier.attempt, ending: prior.ending, standing: row.ended, brief: row.brief,
                    report: earlier.report, check: earlier.check, judgment: earlier.judgment,
                    basis: earlier.judgments?.last(where: { $0.ending == prior.ending })?.basis,
                    commissionedBy: row.commission.turn, spent: peerSpend(row)))
                link = row.follows
            }
            if !previous.isEmpty { entry.previous = Array(previous.reversed()) }
            if turn?.untrustedSteering != false { entry.withholdSpend() }
        }
    }

    static func awaiting(_ jobs: [String]) -> ActionCall {
        ActionCall(action: "agent.read", args: ["await_jobs": .array(jobs.map(JSONValue.string))])
    }
}
