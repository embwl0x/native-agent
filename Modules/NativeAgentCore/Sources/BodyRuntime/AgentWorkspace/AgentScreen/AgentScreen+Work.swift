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
        let named: Bool
        let prefix: String

        var opened: Self { Self(session: session, peer: peer, limited: false, named: true, prefix: prefix) }

        private init(session: String?, peer: String?, limited: Bool, named: Bool, prefix: String) {
            self.session = session
            self.peer = peer
            self.limited = limited
            self.named = named
            self.prefix = prefix
        }

        init(_ workspace: WorkspaceOperation, scope: String?, root: URL) {
            let turn = workspace.turn
            let caller = turn.flatMap { PeerDataTaint.attestedPeerID(turn: $0) }
            let restricted = Self.limits(turn, scope: scope, root: root)
            limited = restricted
            named = !restricted || !workspace.previewing && turn.map { $0.doorPreview == nil && Presences.shown(to: $0) } == true
            let verified = turn?.verifiedSessionID
            session = restricted && verified != scope ? nil : scope
            peer = caller
            prefix = restricted ? "work:" + SHA256Hex.of(utf8: (caller ?? "") + "\u{0}" + (scope ?? "")) + ":" : "work:"
        }

        static func limits(_ turn: Turn?, scope: String?, root: URL) -> Bool {
            turn.flatMap { PeerDataTaint.attestedPeerID(turn: $0) } != nil || turn?.untrustedSteering == true
                || turn?.originPrincipal.hasPrefix("agent:") == true
                || SessionConversation.kind(scope, dataRoot: root)?.isPeerConversation == true
                || scope.map(AgentJob.isID) == true || turn?.workingHelper != nil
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
        struct Moving: Sendable {
            let place: String
            let text: String
            let doing: String?
        }
        let key: String
        let mark: Mark
        let priority: Priority
        let lead: String
        let read: String
        var detail = ""
        var identity = ""
        var previous: Mark?
        var peerSource: String?
        var send: String?
        var program = false
        var moving: Moving?
        var own = false
        var changed: Bool { previous?.fp != mark.fp }
        var needsLook: Bool { priority == .person || priority.rawValue <= Priority.slipping.rawValue }
        func line(_ now: Date, short: Bool) -> String {
            let change: String
            if let previous {
                change = changed ? (previous.line == mark.line ? "changed" : "was " + AgentScreen.clip(previous.line, 46)) : "seen"
            } else { change = "new to view" }
            let elapsed = now.timeIntervalSince1970 - mark.at
            let when = mark.at == Date.distantPast.timeIntervalSince1970 || elapsed < -1 ? "age unknown" : AgentScreen.age(max(0, elapsed)) + " ago"
            return lead + " · " + change + " · " + when + (short ? "" : identity + detail + " · " + read)
        }
    }

    struct DeskMove {
        let move: DeskNextMove
        let priority: WorkMatter.Priority
        let holder: String
        let rest: String?

        init(_ item: DeskItem, in state: DeskState, info: DeskSequencing.ItemPlan?, parked: Bool, limited: Bool, root: URL, now: Date) {
            move = DeskNextMove(item, in: state, plan: info, dataRoot: root, at: now)
            rest = limited ? nil : OwnWork.rest(item)
            switch move {
            case _ where rest != nil: priority = .busy; holder = "Mine"
            case .closed: priority = .observed; holder = "Closed"
            case .owner: priority = .person; holder = "User · decision"
            case .other(let name, let confirmed):
                priority = .other
                holder = limited ? "With another" : "With " + AgentScreen.clip(name, 32) + (confirmed ? "" : " (unconfirmed)")
            case .agent:
                priority = parked ? .busy : .mine
                holder = priority == .mine ? "Mine" : "Mine · parked"
            case .event(.moment(.at(let date))) where date <= now: priority = .slipping; holder = "Mine · due"
            case .event(.cause(.at(let date))) where date <= now: priority = .slipping; holder = "Mine · due"
            case .event(.review), .event(.stopped), .event(.unavailable): priority = .slipping; holder = "Mine · review"
            case .event: priority = info?.blockedByCycle == true ? .slipping : .busy; holder = priority == .slipping ? "Mine · cycle" : "Waiting"
            }
        }
    }

    struct WorkReading: Sendable {
        var rows: [WorkMatter] = []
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
                if world.unread.contains(key) || world.pending.contains(key) && !opening || world.failures[key] != nil {
                    gaps.append(key + (world.pending.contains(key) ? " refreshing" : " unavailable"))
                }
            }
            if audience.limited && audience.session == nil { gaps.append("conversation identity unavailable"); return }
            if !opening && !audience.limited {
                let represented = Set(world.work.map(\.id) + (world.desk?.items.map(\.handle) ?? []))
                for matter in world.waiting.matters where matter.kind == .approval || matter.kind == .inbox {
                    guard matter.records.isDisjoint(with: represented) else { continue }
                    guard matter.sources.allSatisfy({ PeerTrust.ownerTrusts($0, dataRoot: root) }) else { continue }
                    let at = NativeTimestampFormat.parseISO8601FractionalFirst(matter.since) ?? .distantPast
                    let title = AgentScreen.clip(WorkOverviewRead.safe(matter.title), 96)
                    let mark = Mark(fp: SHA256Hex.of(utf8: title), line: "waiting", at: at.timeIntervalSince1970)
                    add("waiting:" + matter.id, mark, .person, "User · " + title, matter.ref)
                }
                if !world.waiting.unavailable.isEmpty { gaps.append("some user decisions unavailable") }
            }
            if !gapsContain(world, "work") { jobs(world) }
            if !gapsContain(world, "held"), let work = world.exchanges { held(work, conversations: world.records) }
            let links = audience.limited ? DeskLinks() : others(world)
            if !gapsContain(world, "desk"), let state = world.desk, let plan = world.deskPlan {
                desk(state, plan: plan, split: world.split, links: links, all: world.includeDesk)
            }
            rows.sort { a, b in
                if a.program != b.program { return !a.program }
                if (a.priority == .person) != (b.priority == .person) { return a.priority == .person }
                if a.priority != b.priority { return a.priority.rawValue < b.priority.rawValue }
                if a.priority == .person { return (a.mark.at, a.key) < (b.mark.at, b.key) }
                if a.changed != b.changed { return a.changed }
                return (a.mark.at, a.key) > (b.mark.at, b.key)
            }
        }

        func underway(_ who: String, _ title: String, at place: String, since: Date?, doing: String? = nil) -> WorkMatter.Moving {
            let time = since.map { " (" + AgentScreen.age(max(0, now.timeIntervalSince($0))) + ")" } ?? ""
            return .init(place: place, text: AgentScreen.clip(who, 24) + ": " + AgentScreen.clip(title, 56) + time, doing: doing)
        }

        private func gapsContain(_ world: AgentWorld, _ key: String) -> Bool {
            world.pending.contains(key) || world.unread.contains(key) || world.failures[key] != nil
        }

        @discardableResult
        mutating func add(_ id: String, _ mark: Mark, _ priority: WorkMatter.Priority, _ lead: String, _ read: String,
                          detail: String = "", identity: String = "", settled: Bool = false, peerSource: String? = nil, send: String? = nil, program: Bool = false,
                          moving: WorkMatter.Moving? = nil, own: Bool = false) -> Bool {
            let key = audience.prefix + id
            let old = seen?.marks[key]
            if settled, old == nil || old?.fp == mark.fp || opening && now.timeIntervalSince1970 - mark.at > 86_400 { return false }
            if let old, old.at > mark.at, old.fp != mark.fp {
                if !gaps.contains("older evidence than last look") { gaps.append("older evidence than last look") }
                return false
            }
            let row = WorkMatter(key: key, mark: mark, priority: priority, lead: lead, read: read, detail: detail, identity: identity, previous: old,
                                 peerSource: peerSource, send: send, program: program, moving: moving, own: own)
            if !opening || row.changed || row.needsLook || moving != nil || audience.peer != nil { rows.append(row) }
            return true
        }

        private mutating func jobs(_ world: AgentWorld) {
            for job in world.work where audience.allows(job.scope) && !job.judged {
                let id = "job:" + job.id
                let mark = job.mark
                if opening, job.needsJudgment, seen?.marks[audience.prefix + id] == mark {
                    continue
                }
                let worker = job.own ? job.helper.map { "my line as " + $0 } ?? "my line" : job.name
                let priority: WorkMatter.Priority
                let next: String
                if job.needsJudgment {
                    priority = .returned
                    next = "Mine · not yet judged"
                } else if job.state == .needsYou {
                    priority = job.asks == .user || job.asks == .elsewhere ? .person : .decision
                    next = switch job.asks {
                    case .user: "The user's · decide"
                    case .elsewhere: "User · decide in " + AgentScreen.clip(job.name, 32)
                    case .agent, nil: "Mine · decide"
                    }
                } else if job.working {
                    priority = job.wait == nil ? .busy : .other
                    next = (job.wait == nil ? "With " : "Waiting for ") + AgentScreen.clip(worker, 32)
                } else {
                    priority = .observed
                    next = job.judgment ?? "ended"
                }
                let title = audience.named ? AgentScreen.clip(job.title, 76) : "brief withheld"
                let who = job.working && job.state != .needsYou ? "" : AgentScreen.clip(worker, 32) + " · "
                let lead = [next, who + job.status, title, AgentJob.shortName(job.id)].joined(separator: " · ")
                var detail = job.evidence.map { " · " + $0 } ?? ""
                if !audience.limited && !opening { detail += " · I asked " + NativeTimestampFormat.local(job.at) }
                if let handle = job.desk, !opening, !audience.limited {
                    if !gapsContain(world, "desk"), let desk = world.desk, let item = desk.commissionItem(handle) {
                        detail += " · desk." + item.alias + " " + AgentScreen.clip(AgentScreen.deskState(item), 48)
                    } else { detail += " · Desk link unconfirmed" }
                }
                if job.needsJudgment && !opening && !audience.limited { detail += job.acceptance.map { " · agent.accept " + $0 } ?? "" }
                let there = world.presences?.presences.first { $0.agent == job.agent && $0.session == job.commission.sessionKey }?.title
                add(id, mark, priority, lead, "agent.read {job:\"\(job.id)\"}", detail: detail,
                    settled: !job.working && !job.needsJudgment,
                    moving: job.state == .working && job.wait == nil && job.inSight && !audience.limited
                        ? underway(worker, there ?? job.title, at: job.commission.sessionKey.map { job.agent + "/" + $0 } ?? id, since: job.at, doing: there.map { _ in "on \"" + AgentScreen.clip(job.title, 60) + "\"" }) : nil)
            }
        }

        private mutating func held(_ work: HeldSends.Work, conversations: [AgentConversationRecord]) {
            if work.unreadable > 0 {
                gaps.append(audience.limited ? "held coverage incomplete" : "held: \(work.unreadable) unreadable")
            }
            let prefix = audience.prefix + "held:"
            var records = work.rows
            let present = Set(records.map(\.id))
            let marks: [String: Mark] = work.scoped ? [:] : seen?.marks ?? [:]
            let missing = marks.compactMap { key, value -> String? in
                guard key.hasPrefix(prefix), HeldSend.openMarks.contains(value.fp) else { return nil }
                let id = String(key.dropFirst(prefix.count))
                return present.contains(id) ? nil : id
            }.sorted()
            if missing.count > 16 { gaps.append("older held outcomes beyond 16") }
            let owner = HeldSends(dataRoot: root)
            for id in missing.prefix(16) {
                let record = owner.read(id)
                if record.unreadable != nil { gaps.append("held outcome unavailable"); continue }
                guard !record.awaited else { gaps.append("held exchange outside current coverage"); continue }
                records.append(record)
            }
            let owners: [String: AgentConversationRecord] = opening ? [:] : Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
            for record in records {
                guard let sent = record.sent, audience.allows(sent), let contact = sent.contact else { continue }
                let state = record.withdrawn != nil ? "withdrawn" : record.answered != nil ? "answered"
                    : record.passed != nil ? "passed over" : HeldSend.openMark
                let at = record.withdrawn?.at ?? record.answered?.at ?? record.passed?.at ?? sent.at
                let late = record.silenceUnreviewed(at: now)
                let next = record.nextMove(at: now)
                let name = AgentScreen.clip(sent.name ?? contact, 32)
                var detail = ""
                if record.awaited && !opening {
                    let owner = sent.row.flatMap { owners[$0] }.flatMap { $0.agent == contact ? $0 : nil }
                    let exchange = owner?.exchanges?.last { $0.id == record.id }
                    let delivered = owner.map { row in
                        exchange.map { AgentMessageStanding.of($0, in: row, contact: name, answered: false).heard } ?? row.acceptedHeldSend(record.id)
                    } == true
                    detail = delivered ? " · delivered, no answer yet" : " · delivery unconfirmed here"
                }
                if !opening && !audience.limited {
                    detail += (sent.byPerson == true ? " · user asked " : " · I asked ") + NativeTimestampFormat.local(sent.at)
                }
                let lead = [next, name, state, "exchange " + String(record.id.prefix(8))].joined(separator: " · ")
                let priority: WorkMatter.Priority
                if late { priority = .slipping }
                else if record.awaited { priority = .other }
                else if record.answered != nil && record.delivered == nil { priority = .mine }
                else { priority = .observed }
                add("held:" + record.id, Mark(fp: record.overdue(at: now) ? HeldSend.overdueMark : state, line: state, at: at.timeIntervalSince1970),
                    priority, lead, HeldSends.readCall(record.id, agent: contact),
                    detail: detail, settled: record.withdrawn != nil || record.delivered != nil || record.owed && !record.awaited, send: record.awaited ? record.id : nil)
            }
        }

        struct DeskLinks {
            var related = Set<String>()
            var represented = Set<String>()
        }

        private mutating func desk(_ state: DeskState, plan: DeskSequencing.Plan, split: DeskSplit, links: DeskLinks, all: Bool) {
            let parked = Set(split.parked.map(\.handle))
            for item in state.items where all || links.related.contains(item.handle) {
                guard !links.represented.contains(item.handle), audience.allows(item) else { continue }
                if item.status.isTerminal && seen?.marks[audience.prefix + "desk:" + item.handle] == nil { continue }
                let info = plan.byHandle[item.handle]
                if info == nil && !item.status.isTerminal { gaps.append("desk." + item.alias + " sequencing") }
                let reading = DeskMove(item, in: state, info: info, parked: parked.contains(item.handle), limited: audience.limited, root: root, now: now)
                let move = reading.move, holder = reading.holder, rest = reading.rest
                let blocks = info?.effectiveBlockers ?? []
                let status = audience.limited ? item.status.rawValue : AgentScreen.deskState(item)
                let condition = audience.limited ? holder : rest ?? move.condition
                let title = audience.named ? item.plainTitle : "linked step"
                var facts = [status, condition, title, holder, item.step?.words ?? ""]
                if !audience.limited {
                    facts += [item.blockedReason ?? "", item.deferUntil ?? "", blocks.joined(separator: ","), item.step?.until ?? "", item.aim?.met ?? ""]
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
                    detail += " · from " + item.origin.rawValue + " " + item.openedAt
                    let next = info == nil ? "sequence unknown" : rest ?? move.comesBack(entry, at: now, handoff: DeskWaitReading.handoff(root)) ?? move.condition
                    detail += " · " + AgentScreen.clip(next, 90)
                    if let entry, !entry.peerBorn {
                        detail += " · " + AgentScreen.clip(entry.step.words, 84)
                        if let until = entry.step.until { detail += " · until " + AgentScreen.clip(until, 54) }
                        if let aim = item.aim { detail += " · aim " + AgentScreen.clip(aim.met, 54) }
                    }
                    if !blocks.isEmpty { detail += " · blocked by " + AgentScreen.clip(blocks.joined(separator: ", "), 96) }
                    if let reason = item.blockedReason { detail += " · " + AgentScreen.clip(reason, 64) }
                    if info?.isDeferred == true, let until = item.deferUntil { detail += " · deferred until " + AgentScreen.clip(until, 36) }
                }
                let filed = item.origin == .agent
                    && NativeTimestampFormat.parseISO8601FractionalFirst(item.openedAt).map { at.timeIntervalSince($0) < 1 } == true
                let own = !audience.limited && (filed || seen?.marks[Seen.own(item.handle)]?.fp == item.updatedAt)
                add("desk:" + item.handle, mark, reading.priority, lead, "app {item:\"\(name)\"}", detail: detail,
                    settled: item.status.isTerminal, own: own && reading.priority != .slipping)
            }
        }
    }
}

extension HeldSend {
    func nextMove(at now: Date) -> String {
        if silenceUnreviewed(at: now) { return "Mine · review silence" }
        if awaited { return "Awaiting reply" }
        return answered != nil && delivered == nil ? "Mine · read answer" : "No longer waiting"
    }
}
