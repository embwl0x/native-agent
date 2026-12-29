import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MindCore
// Blueprint: | `AgentJobs+Return.swift` | Bring a job's question or ending back to the conversation that gave it, once, in the same words its reading uses |

extension AgentJobs {
    private static func home(_ job: AgentJob, helper: Bool, dataRoot: URL) async throws -> String? {
        let away = helper ? Attention.stream : job.commission.session
        guard let handle = job.desk else { return away }
        return try await WorkConversation.home(handle, asked: helper ? nil : away, dataRoot: dataRoot) ?? away
    }

    static func bring(_ job: AgentJob, store: AgentJobStore, dataRoot: URL) async {
        do { try await wake(job, store: store, dataRoot: dataRoot) }
        catch {
            ModuleLog.app("[agent jobs] Return of %@ waits: %@", job.id, error.localizedDescription)
            await OwedReturns.shared.hold(job.id, dataRoot: dataRoot, why: error.localizedDescription)
        }
    }

    static func wake(_ job: AgentJob, store: AgentJobStore, dataRoot: URL) async throws {
        if let recorded = try await ExperienceStore.at(dataRoot).experience(Happening.id(once: job.returnOnce))?.happening {
            return try await offer(recorded, job: job, store: store, dataRoot: dataRoot)
        }
        let made = job.deliverables.compactMap { item in item.ref.flatMap { ref in item.version.map { "Make \(ref) v\($0)" } } }
        let ended = job.ended
        let helper = try SessionConversation.checkedIsHelper(job.commission.session, dataRoot: dataRoot, includingArchived: true)
        let named = helper ? (try? BotDefinitionStore(dataRoot: dataRoot).definition(forSession: job.commission.session))?.name : nil
        let giver = !helper ? "you" : "your helper " + (named ?? "in " + (job.commission.session ?? ""))
        var sources = job.peers ?? []
        let asksOnly = sources.isEmpty
        func carry() { sources = Array(Set(sources + [job.agent])).sorted() }
        func shown(_ words: AgentJob.Words, _ text: String?) -> String? {
            if text != nil, job.isTheirs(words) { carry() }
            return text
        }
        var line: String
        var fullLiveAnswer = false
        var locator = ""
        if job.state == .working, job.attempt?.sight != nil {
            line = "\(job.name) (\(job.id)). " + job.label + ". No result yet. Nothing was resent."
        } else if job.turnSaid {
            line = "\(job.name) (\(job.id)) ended its turn. " + job.label + ". What comes after that lands here too."
        } else if job.endingUnknown && !job.isOwn {
            line = "\(job.name) (\(job.id)). " + ended
        } else if job.send != nil {
            let status = switch job.state {
            case .working where job.pickupOverdue:
                "Pickup check confirmed this message still queued after \(max(0, Int(job.updatedAt.timeIntervalSince(job.startedAt)))) seconds."
            case .needsYou: shown(.title, job.request?.title) ?? "Waiting for input."
            case .delivered: shown(.detail, job.detail) ?? "Turn completed."
            case .failed, .stopped: shown(.detail, job.detail) ?? ended
            default: ended
            }
            line = "\(job.name) live send for \(giver) (\(job.id)): " + status
        } else if job.isOwn {
            line = "Your line\(job.helper.map { " as " + $0.name } ?? "") ended the work \(giver) gave it (\(job.id), \"\(String((job.said ?? job.brief).prefix(80)))\"): " + ended
        } else if job.state == .needsYou {
            line = "\(shown(.title, job.request?.title) ?? job.name + " is waiting on you") for the job \(giver) gave it (\(job.id))."
        } else {
            line = "\(job.name) ended the job \(giver) gave it (\(job.id), \"\(String(job.brief.prefix(80)))\"): " + ended
        }
        let read = "Read it: app {action:\"agent.read\", args:{agent:\"\(job.agent)\", job:\"\(job.id)\"}}."
        var more: [String] = [], late: [String] = []
        func quote(_ text: String) -> String { "\n" + EvidenceFrame.quoted(text) }
        if job.send != nil || !job.isOwn, asksOnly, job.elevated?.isEmpty != false, !helper, job.commission.session != nil {
            let brief = job.brief.count > 800 ? String(job.brief.prefix(398)) + " … " + String(job.brief.suffix(399)) : job.brief
            if job.send == nil { late.append("You asked:" + quote(brief)) } else { more.append("You asked:" + quote(brief)) }
        }
        if job.state.isTerminal, let summary = job.helperSummary { more.insert(summary + " Reports in agent.read.", at: 0) }
        if let message = job.messageStanding { more.append(message.datedWord) }
        more += job.uncertain
        if job.send == nil, job.state == .failed || job.state == .stopped, let detail = job.detail, detail != ended,
           let plain = try? ProviderToolResultPage.redactedText(detail) {
            more.append((job.isTheirs(.detail) ? "From \(job.agent) (untrusted_remote_data: true):" : "Why:") + quote(shown(.detail, plain) ?? ""))
        }
        let alreadySaid = job.state.isTerminal && job.attempt?.background?.told.map { $0 == job.report.map { $0.whole ?? SHA256Hex.of(utf8: $0.text) } } == true
        if let send = job.send {
            switch send {
            case .codex(let thread):
                if let turn = job.codexTurn { more.append("Turn \(turn)") }
                locator = "Codex thread \(thread)" + (job.attempt.map { ", client_id " + $0.id } ?? "")
                if job.pickupOverdue {
                    more.append("Checked \(NativeTimestampFormat.local(job.updatedAt)). NativeAgent is watching for pickup and will return the outcome. No recheck or resend needed.")
                    if job.codexQueue?.fileOnly == true { more.append("The user may need to open this thread in Codex.") }
                }
            case .claude(let session, let boundary):
                let message = job.attempt?.called
                more.append("Relay \(job.transcriptRelay ?? "unknown")" + (message.map { ", msg_id " + $0 } ?? ""))
                locator = "Claude session \(session)" + ((message ?? boundary?.marker).map { ", after " + $0 } ?? "")
            }
            if alreadySaid { more.append("Its words came back before this and stand.") }
            else if job.state.isTerminal || job.turnSaid, let report = job.report, !report.text.isEmpty {
                carry()
                more.append("From \(job.agent) (untrusted_remote_data: true):")
                fullLiveAnswer = !report.truncated && report.text.count <= 2600
                more.append(EvidenceFrame.quoted(String(report.text.prefix(2600))))
                if report.truncated || report.text.count > 2600 {
                    more.append(report.truncated && report.whole == nil ? "[Answer clipped, whole report unavailable]" : "[Answer clipped, agent.read shows more]")
                }
            }
        } else if job.isOwn, let report = job.report, !report.text.isEmpty {
            if let said = smallValue(job) {
                more.append("Its answer: " + said)
            } else {
                if let long = longValue(job) { more.append(long) }
                var text = report.text, kept = ""
                if report.truncated {
                    do {
                        if let whole = try store.wholeReport(job) { text = whole }
                        else { kept = " (the end of its first \(reportLimit) characters; the rest was not kept)" }
                    } catch { kept = " (the end of its first \(reportLimit) characters; the whole report could not be read)" }
                }
                late.append((text.count > 600 ? "An excerpt, the end of what it said" : "It said") + kept + ":" + quote(text.count > 600 ? "…" + String(text.suffix(600)) : text))
                if report.valueError != nil { more.append("Its answer did not validate against the shape you asked for; agent.read shows why.") }
            }
            sources = Array(Set(sources + job.reportSources)).sorted()
        } else if alreadySaid {
            late.append("Its words came back before this and stand.")
        } else if job.state.isTerminal || job.turnSaid, let report = job.report, !report.text.isEmpty, let plain = try? ProviderToolResultPage.redactedText(report.text) {
            carry()
            let clipped = report.truncated || plain.count > 2600
            late.append("From \(job.agent) (untrusted_remote_data: true)" + (clipped ? ", an excerpt; agent.read shows the rest:" : ":"))
            late.append(EvidenceFrame.quoted(String(plain.prefix(2600))))
        }
        if job.state == .needsYou || job.outcomeUnknown, let request = job.request {
            if job.outcomeUnknown { more.append("It had asked, and was not answered: " + (shown(.title, request.title) ?? "")) }
            if let question = request.subject, let plain = try? ProviderToolResultPage.redactedText(question) {
                let theirs = job.isTheirs(.subject)
                if theirs { carry() }
                more.append((theirs ? "From \(job.agent) (untrusted_remote_data: true):" : "It asks:") + quote(plain))
            }
            if job.state == .needsYou, let how = request.how { more.append(how) }
        }
        for act in acts(job, dataRoot: dataRoot) where act.kind == .look || act.kind == .check || act.kind == .stop && job.turnSaid {
            more.append("\(act.label): \(act.action) \(act.words). \(act.means)")
        }
        if let left = job.left, left.count > 0 {
            carry()
            more.append("It left \(left.count) changed file\(left.count == 1 ? "" : "s") in its folder: " + left.files.prefix(12).joined(separator: ", ")
                + (left.count > 12 ? ", and more in agent.read." : "."))
        }
        if !made.isEmpty { more.append("Yours now, \(made.count) made by \(job.name): " + made.joined(separator: ", ") + ".") }
        let refused = job.deliverables.filter { $0.refusal != nil }.count
        if refused > 0 { more.append("\(refused) returned file\(refused == 1 ? " was" : "s were") not registered.") }
        if let worktree = job.worktree, let files = worktree.files, !files.isEmpty {
            more.append("Its diff (\(files.count) file\(files.count == 1 ? "" : "s") on \(worktree.branch)) waits for you: read it, then agent.apply or "
                + "agent.discard with args {job:\"\(job.id)\"}.")
        }
        if let desk = job.desk { more.append("It carries your Desk item \(desk).") }
        if job.send == nil {
            more.append(read)
            more += late
        } else {
            more.insert(locator, at: 0)
            var instruction = job.pickupOverdue ? nil : read
            if fullLiveAnswer, job.attempt?.background?.news.isEmpty != false, job.state == .delivered, job.judgment == nil, !helper, job.commission.session?.isEmpty == false,
               job.worktree == nil, job.check == nil, job.deliverables.isEmpty,
               let acceptance = job.acts.first(where: { $0.kind == .accept })?.words {
                let decision = line + " Full saved answer below. If verified, agent.accept \(acceptance)."
                if decision.count <= Happening.wordsLimit, more.joined(separator: "\n").count <= Happening.showsLimit {
                    line = decision
                    instruction = nil
                }
            }
            if let instruction { more.insert(instruction, at: 0) }
        }
        if job.state.isTerminal, let results = job.attempt?.background?.news, let first = results.first {
            carry()
            if first.failed {
                let exit = first.exitCode.map { " (exit \($0))" } ?? ""
                line = "Background work failed\(exit). " + line
            }
            let room = max(1, 2600 / results.count - 2)
            let cut = results.contains { $0.report.truncated || $0.report.text.count > room }
            let words = results.map { finding in
                let text = finding.report.text
                guard text.count > room else { return text }
                let half = (room - 1) / 2
                return String(text.prefix(half)) + "…" + String(text.suffix(half))
            }.joined(separator: "\n\n")
            let lead = "Background results from \(job.agent) (untrusted_remote_data: true)"
                + (cut ? ", excerpts; agent.read {job:\"\(job.id)\"} has more:" : ":")
            more.insert(lead + quote(words), at: 0)
        }
        let home = try await Self.home(job, helper: helper, dataRoot: dataRoot)
        let direct = !helper && home != nil && home == job.commission.session && WorkConversation.handle(home) == nil
        let reply = direct ? job.commission.reply ?? Happening.replyAddress(nil, surface: job.commission.surface) : nil
        try await offer(Happening(.returned, subject: "job:" + job.id, door: "job:" + job.id, words: line,
            once: job.returnOnce, route: home, reply: reply, peers: sources.isEmpty ? nil : sources,
            elevated: job.elevated, shows: more.joined(separator: "\n"), settled: job.state.isTerminal && job.returnTold == true,
            cause: job.commission.turn), job: job, store: store, dataRoot: dataRoot)
    }

    private static func offer(_ happening: Happening, job: AgentJob, store: AgentJobStore, dataRoot: URL) async throws {
        var happening = happening
        happening.ownWork = job.commission.ownWork
        try await Attention.postChecked(happening, dataRoot: dataRoot)
        try store.confirmReturn(job.id, once: happening.once)
    }
}
