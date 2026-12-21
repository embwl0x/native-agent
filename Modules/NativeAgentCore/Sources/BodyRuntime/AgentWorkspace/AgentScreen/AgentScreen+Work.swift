import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import MindCore
// Blueprint: | `AgentScreen+Work.swift` | Scope and rank next moves and distinguish confirmed contact delivery from an awaited answer |

extension AgentScreen {
    struct WorkAudience: Sendable {
        let session: String?
        let peer: String?
        let limited: Bool
        let prefix: String

        init(_ workspace: WorkspaceOperation, scope: String?, root: URL) {
            let turn = workspace.turn
            let caller = turn.flatMap { PeerDataTaint.attestedPeerID(turn: $0) }
            let restricted = caller != nil || turn?.untrustedSteering == true
                || turn?.originPrincipal.hasPrefix("agent:") == true
                || SessionConversation.kind(scope, dataRoot: root)?.isPeerConversation == true
                || scope.map(AgentJob.isID) == true || turn?.workingHelper != nil
            limited = restricted
            let verified = turn?.verifiedSessionID
            session = restricted && verified != scope ? nil : scope
            peer = caller
            prefix = restricted ? "work:" + SHA256Hex.of(utf8: (caller ?? "") + "\u{0}" + (scope ?? "")) + ":" : "work:"
        }

        func allows(_ scope: String?) -> Bool { !limited || (session != nil && scope == session) }

        func allows(_ sent: HeldSend.Line) -> Bool {
            if allows(sent.scope) { return true }
            guard let peer, let session, sent.contact == "peer:" + peer,
                  let conversation = ContactCaller.held(sent.conversation, peer: peer) else { return false }
            return ContactThread.session(owner: peer, conversation: conversation) == session
        }

        func allows(_ item: DeskItem) -> Bool {
            guard limited else { return true }
            guard let step = item.step, allows(step.session), let peer else { return false }
            return step.origin == "agent:peer:" + peer || step.origin == "agent:" + peer
        }
    }

    struct WorkMatter: Sendable {
        enum Priority: Int, Sendable {
            case returned, decision, slipping, mine, person, other, busy, observed
        }
        let key: String
        let mark: Mark
        let priority: Priority
        let lead: String
        let read: String
        var detail = ""
        var previous: Mark?
        var peerSource: String?
        var changed: Bool { previous?.fp != mark.fp }
        var needsLook: Bool { priority.rawValue <= Priority.slipping.rawValue }
        func line(_ now: Date, short: Bool) -> String {
            let change: String
            if let previous {
                change = changed ? (previous.line == mark.line ? "changed" : "was " + AgentScreen.clip(previous.line, 46)) : "seen"
            } else { change = "new to view" }
            let elapsed = now.timeIntervalSince1970 - mark.at
            let when = mark.at == Date.distantPast.timeIntervalSince1970 || elapsed < -1 ? "age unknown" : AgentScreen.age(max(0, elapsed)) + " ago"
            return lead + " · " + change + " · " + when + (short ? "" : detail + " · " + read)
        }
    }

    struct WorkReading: Sendable {
        var rows: [WorkMatter] = []
        var seenReturns = 0
        var gaps: [String] = []
        let audience: WorkAudience
        let now: Date
        let root: URL
        let seen: Seen?
        let opening: Bool

        init(world: AgentWorld, audience: WorkAudience, now: Date, root: URL, seen: Seen?, opening: Bool = false) {
            self.audience = audience
            self.now = now
            self.root = root
            self.seen = seen
            self.opening = opening
            if let problem = seen?.problem { gaps.append(audience.limited ? "last look unavailable" : problem) }
            for key in ["work", "held", "desk"] {
                if world.unread.contains(key) || world.pending.contains(key) || world.failures[key] != nil {
                    gaps.append(key + (world.pending.contains(key) ? " refreshing" : " unavailable"))
                }
            }
            if audience.limited && audience.session == nil { gaps.append("conversation identity unavailable"); return }
            if !gapsContain(world, "work") { jobs(world) }
            if !gapsContain(world, "held"), let work = world.exchanges { held(work, conversations: world.records) }
            if !gapsContain(world, "desk"), let state = world.desk, let plan = world.deskPlan { desk(state, plan: plan, split: world.split) }
            if !opening && !audience.limited { catalogs(world) }
            rows.sort { a, b in
                if a.priority != b.priority { return a.priority.rawValue < b.priority.rawValue }
                if a.changed != b.changed { return a.changed }
                return (a.mark.at, a.key) > (b.mark.at, b.key)
            }
        }

        private func gapsContain(_ world: AgentWorld, _ key: String) -> Bool {
            world.pending.contains(key) || world.unread.contains(key) || world.failures[key] != nil
        }

        mutating func add(_ id: String, _ mark: Mark, _ priority: WorkMatter.Priority, _ lead: String, _ read: String,
                          detail: String = "", settled: Bool = false, peerSource: String? = nil) {
            let key = audience.prefix + id
            let old = seen?.marks[key]
            if settled && (old == nil || old?.fp == mark.fp) { return }
            if let old, old.at > mark.at, old.fp != mark.fp {
                if !gaps.contains("older evidence than last look") { gaps.append("older evidence than last look") }
                return
            }
            let row = WorkMatter(key: key, mark: mark, priority: priority, lead: lead, read: read, detail: detail, previous: old,
                                 peerSource: peerSource)
            if !opening || row.changed || row.needsLook || audience.peer != nil { rows.append(row) }
        }

        private mutating func jobs(_ world: AgentWorld) {
            for job in world.work where audience.allows(job.scope) {
                let id = "job:" + job.id
                let mark = job.mark
                if opening, job.needsJudgment, seen?.marks[audience.prefix + id] == mark {
                    seenReturns += 1
                    continue
                }
                let worker = job.own ? job.helper.map { "my line as " + $0 } ?? "my line" : job.name
                let priority: WorkMatter.Priority
                let next: String
                if job.needsJudgment {
                    priority = .returned
                    next = "Mine · not yet judged"
                } else if job.state == .needsYou {
                    priority = .decision
                    next = "Mine · decide"
                } else if job.working {
                    priority = job.wait == nil ? .busy : .other
                    next = (job.wait == nil ? "With " : "Waiting for ") + AgentScreen.clip(worker, 32)
                } else {
                    priority = .observed
                    next = job.judgment ?? "ended"
                }
                let title = audience.limited ? "brief withheld" : AgentScreen.clip(job.title, 76)
                let who = job.working && job.state != .needsYou ? "" : AgentScreen.clip(worker, 32) + " · "
                let lead = [next, who + job.status, title, String(job.id.prefix(12))].joined(separator: " · ")
                var detail = job.check.map { " · check " + $0 } ?? (job.needsJudgment ? " · no verified check" : "")
                if let evidence = job.evidence { detail += " · " + evidence }
                if let handle = job.desk, !opening, !audience.limited {
                    if !gapsContain(world, "desk"), let desk = world.desk, let item = desk.commissionItem(handle) {
                        detail += " · desk." + item.alias + " " + AgentScreen.clip(AgentScreen.deskState(item), 48)
                    } else { detail += " · Desk link unconfirmed" }
                }
                if job.needsJudgment && !opening && !audience.limited { detail += " · agent.accept {ending:\"\(job.once)\"}" }
                add(id, mark, priority, lead, "agent.read {job:\"\(job.id)\"}", detail: detail,
                    settled: !job.working && !job.needsJudgment)
            }
        }

        private mutating func held(_ work: HeldSends.Work, conversations: [AgentConversationRecord]) {
            if work.omitted > 0 || work.unreadable > 0 {
                gaps.append(audience.limited ? "held coverage incomplete" : "held: \(work.omitted) beyond limit, \(work.unreadable) unreadable")
            }
            let prefix = audience.prefix + "held:"
            var records = work.rows
            let present = Set(records.map(\.id))
            let marks: [String: Mark] = work.scoped ? [:] : seen?.marks ?? [:]
            let missing = marks.compactMap { key, value -> String? in
                guard key.hasPrefix(prefix), value.fp == "awaited" else { return nil }
                let id = String(key.dropFirst(prefix.count))
                return present.contains(id) ? nil : id
            }.sorted()
            if missing.count > 16 { gaps.append("older held outcomes beyond 16") }
            let owner = HeldSends(dataRoot: root)
            for id in missing.prefix(16) {
                let record = owner.read(id)
                if record.unreadable != nil { gaps.append("held outcome unavailable"); continue }
                guard !record.owed else { gaps.append("held exchange outside current coverage"); continue }
                records.append(record)
            }
            let owners: [String: AgentConversationRecord] = opening ? [:] : Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
            for record in records {
                guard let sent = record.sent, audience.allows(sent), let contact = sent.contact else { continue }
                let state = record.withdrawn != nil ? "withdrawn" : record.answered != nil ? "answered" : "awaited"
                let at = record.withdrawn?.at ?? record.answered?.at ?? sent.at
                let late = record.owed && sent.byPerson != true && HeldSends.silenceReview.contains(now.timeIntervalSince(sent.at))
                let next = late ? "Mine · review silence" : record.owed ? "Awaiting reply"
                    : record.answered != nil && record.delivered == nil ? "Mine · read answer" : "No longer waiting"
                let name = AgentScreen.clip(sent.name ?? contact, 32)
                var detail = ""
                if record.owed && !opening {
                    let owner = sent.row.flatMap { owners[$0] }.flatMap { $0.agent == contact ? $0 : nil }
                    let exchange = owner?.exchanges?.last { $0.id == record.id }
                    let delivered = owner?.acceptedHeldSend(record.id) == true || exchange?.deliveredAt != nil || exchange?.recipientEvidence != nil
                    detail = delivered ? " · delivered, no answer yet" : " · delivery unconfirmed here"
                }
                if record.owed, let question = sent.text, !audience.limited { detail += " · asked " + AgentScreen.clip(question, 84) }
                let lead = [next, name, state, "exchange " + String(record.id.prefix(8))].joined(separator: " · ")
                let priority: WorkMatter.Priority
                if late { priority = .slipping }
                else if record.owed { priority = .other }
                else if record.answered != nil && record.delivered == nil { priority = .mine }
                else { priority = .observed }
                add("held:" + record.id, Mark(fp: state, line: state, at: at.timeIntervalSince1970),
                    priority, lead, HeldSends.readCall(record.id, agent: contact),
                    detail: detail, settled: record.withdrawn != nil || record.delivered != nil)
            }
        }

        private mutating func desk(_ state: DeskState, plan: DeskSequencing.Plan, split: DeskSplit) {
            let parked = Set(split.parked.map(\.handle))
            for item in state.items where audience.allows(item) {
                if item.status.isTerminal && seen?.marks[audience.prefix + "desk:" + item.handle] == nil { continue }
                let info = plan.byHandle[item.handle]
                if info == nil && !item.status.isTerminal { gaps.append("desk." + item.alias + " sequencing") }
                let move = DeskNextMove(item, in: state, plan: info, dataRoot: root, at: now)
                let priority: WorkMatter.Priority
                let holder: String
                switch move {
                case .closed: priority = .observed; holder = "Closed"
                case .owner: priority = .person; holder = "User · decision"
                case .other(let name, let confirmed):
                    priority = .other
                    holder = audience.limited ? "With another" : "With " + AgentScreen.clip(name, 32) + (confirmed ? "" : " (unconfirmed)")
                case .agent:
                    priority = parked.contains(item.handle) ? .busy : .mine
                    holder = priority == .mine ? "Mine" : "Mine · parked"
                case .event(.moment(.at(let date))) where date <= now: priority = .slipping; holder = "Mine · due"
                case .event(.cause(.at(let date))) where date <= now: priority = .slipping; holder = "Mine · due"
                case .event(.review), .event(.stopped), .event(.unavailable): priority = .slipping; holder = "Mine · review"
                case .event: priority = info?.blockedByCycle == true ? .slipping : .busy; holder = priority == .slipping ? "Mine · cycle" : "Waiting"
                }
                let blocks = info?.effectiveBlockers ?? []
                let status = audience.limited ? item.status.rawValue : AgentScreen.deskState(item)
                let condition = audience.limited ? holder : move.condition
                let title = audience.limited ? "linked step" : item.plainTitle
                var facts = [status, condition, title, holder, item.step?.words ?? ""]
                if !audience.limited {
                    facts += [item.blockedReason ?? "", item.deferUntil ?? "", blocks.joined(separator: ","), item.step?.until ?? ""]
                }
                let at = NativeTimestampFormat.parseISO8601FractionalFirst(item.updatedAt) ?? .distantPast
                let summary = AgentScreen.clip(status + " · " + condition, 80)
                let mark = Mark(fp: SHA256Hex.of(utf8: facts.joined(separator: "\u{0}")), line: summary,
                                at: at.timeIntervalSince1970)
                let name = "desk." + item.alias
                let lead = holder + " · " + name + " " + AgentScreen.clip(title, 60) + " · " + AgentScreen.clip(status, 40)
                var detail = ""
                if !opening && !audience.limited && !item.status.isTerminal {
                    let entry = MyQueue.entry(item)
                    let next = info == nil ? "sequence unknown" : move.comesBack(entry, at: now) ?? move.condition
                    detail = " · " + AgentScreen.clip(next, 90)
                    if let entry, !entry.peerBorn {
                        detail += " · " + AgentScreen.clip(entry.step.words, 84)
                        if let until = entry.step.until { detail += " · until " + AgentScreen.clip(until, 54) }
                    }
                    if !blocks.isEmpty { detail += " · blocked by " + AgentScreen.clip(blocks.joined(separator: ", "), 96) }
                    if let reason = item.blockedReason { detail += " · " + AgentScreen.clip(reason, 64) }
                    if info?.isDeferred == true, let until = item.deferUntil { detail += " · deferred until " + AgentScreen.clip(until, 36) }
                }
                add("desk:" + item.handle, mark, priority, lead, "app {item:\"\(name)\"}", detail: detail, settled: item.status.isTerminal)
            }
        }
    }
}
