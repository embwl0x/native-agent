import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `OwedAsk.swift` | Fold each latest ask once with the commission, receiver and Desk steps that actually name it |

struct OwedAsk {
    typealias Priority = AgentScreen.WorkMatter.Priority
    let here: Presence
    let title: String
    var move: String
    var priority: Priority
    var at: Date
    var question: String?
    var links: [String] = []
    var related = Set<String>()
    var represented: String?
    var group = false

    var key: String {
        guard let launcher = here.launcher else { return here.ask ?? here.address }
        return here.agent + ":runs:" + SHA256Hex.of(utf8: launcher + "\u{0}" + (here.folder ?? ""))
    }

    var lead: String {
        let line = [move, AgentScreen.clip(here.name, 30), title].joined(separator: " · ")
        return line + (question.map { " · " + AgentScreen.clip(String($0.suffix(140)), 140) } ?? "")
    }

    var identity: String {
        var words = links
        if !group {
            let who = here.exchange.by ?? (here.request == nil ? "source unknown" : "user")
            let when = here.exchange.askedAt.map { NativeTimestampFormat.plainZulu($0) } ?? "time unknown"
            words.append("from " + who + " " + when)
            if let id = here.exchange.id {
                words.append("ask " + id)
                if here.known != .recorded(.codex) { words.append(here.agent) }
            }
        }
        return words.map { " · " + $0 }.joined()
    }

    var detail: String {
        var words: [String] = []
        if !group {
            if let folder = here.folder { words.append(AgentScreen.clip((Told(folder).text as NSString).abbreviatingWithTildeInPath, 80)) }
            if let request = here.request, !request.hasPrefix(String(title.prefix(40))), here.title != nil {
                words.append(AgentScreen.clip(request, 96))
            }
            if here.known == .chat, let additions = here.progress {
                words.append("added " + AgentScreen.clip(additions, 176))
            } else if question == nil, represented == nil, here.exchange.outside == nil, let text = here.why ?? here.closing ?? here.progress {
                words.append(AgentScreen.clip(text, 176))
            }
        }
        return words.map { " · " + $0 }.joined()
    }

    static func lastVisit(_ turn: Turn) -> Date? {
        if let visit = UserTurnStamp.visit(turn) { return visit.previous }
        return (try? UserTurnStamp.read(turn.dataRoot)).map { Date(timeIntervalSince1970: $0.at) }
    }

    static func read(_ reading: Presences.Reading, world: AgentWorld, root: URL, now: Date) -> [OwedAsk] {
        let all = reading.presences, lastVisit = world.lastVisit
        let desk = world.linkDesk ? world.desk : nil
        let parked = Set(world.split.parked.map(\.handle))
        let names = titles(all.filter { $0.launcher == nil })
        var refs: [String: [DeskItem]] = [:]
        for item in desk?.items ?? [] {
            for ref in item.refs {
                guard case .agent(let agent, let turn?, let session?) = ref.kind else { continue }
                refs[agent + ":" + session + ":" + turn, default: []].append(item)
            }
        }
        let incoming = Dictionary(grouping: all.filter { $0.exchange.incoming != nil }) { $0.exchange.incoming ?? "" }
        var from: [String: [String]] = [:]
        var to: [String: [String]] = [:]
        var unclaimed = Set<String>()
        for sender in all where !sender.exchange.sent.isEmpty {
            for (id, target) in sender.exchange.sent.sorted(by: { $0.key < $1.key }) {
                let matched = incoming[id]?.filter { $0.agent == sender.agent }
                let addressed = all.filter { $0.agent == sender.agent && ($0.socket == target || $0.session == target) }
                let receiver = matched?.count == 1 ? matched?.first : addressed.count == 1 ? addressed.first : nil
                let taken = matched?.count == 1 && receiver?.exchange.reply != nil
                let status = taken ? " · taken up" : " · pickup unconfirmed"
                if !taken { unclaimed.insert(sender.address) }
                if let receiver { from[receiver.address, default: []].append("from " + short(sender.session) + status) }
                let name = receiver.map { short($0.session) } ?? (UUID(uuidString: target) == nil ? "another session" : short(target))
                to[sender.address, default: []].append("to " + name + status)
            }
        }
        var runs: [String: [Presence]] = [:]
        var found: [OwedAsk] = []
        let asking = world.waiting.refs(.agent)
        var commissioned: [String: [String: [AgentScreen.JobGlance]]] = [:]
        for job in world.work {
            if let key = job.commission.sessionKey { commissioned[job.agent, default: [:]][key, default: []].append(job) }
        }
        for here in all {
            let jobs = commissioned[here.agent]?[here.session] ?? []
            if jobs.contains(where: { $0.commission.holds(here) }) { continue }
            if let launcher = here.launcher {
                let key = [here.agent, launcher, here.folder ?? ""].joined(separator: "\u{0}")
                runs[key, default: []].append(here)
                continue
            }
            let turn = here.exchange
            let end = turn.endedAt ?? here.stopped
            let at = here.standing == .working ? here.moved ?? here.since : end ?? here.since ?? here.moved
            var ask = Self(here: here, title: names[here.address] ?? short(here.session), move: "Move unknown",
                           priority: .observed, at: at ?? .distantPast)
            if here.known == .chat, end == nil {
                ask.move = "Mine · no recorded ending"
                ask.priority = .mine
            }
            if !jobs.isEmpty && (turn.id == nil || turn.relay != nil || jobs.contains(where: { $0.working && $0.commission.called == nil })) {
                ask.links.append("job link uncertain · " + jobs.map { AgentJob.shortName($0.id) }.sorted().joined(separator: ", "))
            }
            if let transfers = from[here.address] { ask.links += transfers }
            else if let sender = turn.sender {
                ask.links.append("from " + short(sender) + (turn.reply == nil ? " · pickup unconfirmed" : " · taken up"))
            }
            ask.links += to[here.address] ?? []
            if case .recorded = here.known, here.questionAt != nil, world.waiting.isRead, !asking.contains(here.address) {
                ask.move = "Ended with a question"
                ask.question = here.question
            } else if here.standing == .waiting || (here.question ?? turn.question) != nil && here.standing != .working {
                ask.priority = .person
                ask.move = "User · waiting"
                ask.question = here.question ?? turn.question
            } else if here.standing == .working {
                ask.priority = .busy
                ask.move = "Working"
            } else if unclaimed.contains(here.address) {
                ask.priority = .slipping
                ask.move = "No confirmed taker"
            } else if let outside = turn.outside {
                ask.priority = .other
                ask.move = "Outside · " + AgentScreen.clip(outside, 64)
                ask.links.append(desk == nil ? "watch unknown" : "no linked watch")
            } else if here.ended == .unrecorded && here.standing == .closed {
                ask.priority = .slipping
                ask.move = "Closed · no recorded ending"
            } else if here.ended == .failed || here.ended == .stopped || here.stop == .spent {
                ask.priority = .slipping
                ask.move = "Unclaimed · " + (here.stop?.rawValue ?? "stopped")
            } else if here.ended == .answered {
                if !turn.sent.isEmpty { ask.move = "Handed on" }
                else if let end, let lastVisit, end > lastVisit {
                    ask.priority = .person
                    ask.move = "User · ended since last message"
                } else { ask.move = lastVisit == nil ? "Ended · return unknown" : "Nobody · ended here" }
            }
            if here.standing == .closed, [.person, .slipping].contains(ask.priority), let at,
               lastVisit.map({ $0 > at }) ?? true, now.timeIntervalSince(at) > 86_400 {
                ask.priority = .observed
                ask.move = "Resting · closed over a day ago"
            }
            if let desk, let plan = world.deskPlan, let key = here.ask, let linked = refs[key] {
                ask.apply(linked, state: desk, plan: plan, parked: parked, root: root, now: now)
            }
            found.append(ask)
        }
        for group in runs.values {
            guard let latest = group.max(by: { ($0.since ?? .distantPast, $0.session) < ($1.since ?? .distantPast, $1.session) }),
                  let launcher = latest.launcher else { continue }
            let working = group.count { $0.standing == .working }
            let place = latest.folder.map { " in " + AgentScreen.clip(Told(URL(fileURLWithPath: $0).lastPathComponent).text, 40) } ?? ""
            let name = UUID(uuidString: launcher) == nil ? launcher : "session " + short(launcher)
            let label = "\(group.count) " + (group.count == 1 ? "run" : "runs") + " by " + name + place
            let standing = latest.known == .chat ? "Helper sessions" : "\(working) working"
            if let parent = found.firstIndex(where: { $0.here.session == launcher && $0.here.agent == latest.agent }) {
                found[parent].links.append("started \(group.count) · \(working) working")
            }
            found.append(Self(here: latest, title: label, move: standing, priority: .observed,
                              at: latest.since ?? .distantPast, group: true))
        }
        return found
    }

    private mutating func apply(_ linked: [DeskItem], state: DeskState, plan: DeskSequencing.Plan, parked: Set<String>, root: URL, now: Date) {
        let items = linked.compactMap { item -> (DeskItem, AgentScreen.DeskMove)? in
            guard NativeCognitionRuntime.deskProvenanceTrusted(item, trusts: { PeerTrust.ownerTrusts($0, dataRoot: root) }),
                  related.insert(item.handle).inserted else { return nil }
            let info = plan.byHandle[item.handle]
            return (item, AgentScreen.DeskMove(item, in: state, info: info, parked: parked.contains(item.handle), limited: false, root: root, now: now))
        }.sorted { left, right in
            let (a, first) = left, (b, second) = right
            if first.move == .owner || second.move == .owner {
                if first.move != second.move { return first.move == .owner }
                return (a.updatedAt, a.handle) < (b.updatedAt, b.handle)
            }
            if a.status.isTerminal != b.status.isTerminal { return !a.status.isTerminal }
            return (a.updatedAt, a.handle) > (b.updatedAt, b.handle)
        }
        let asked = priority == .person && question != nil
        for (item, reading) in items {
            let name = "desk." + item.alias
            guard represented == nil, !asked, here.standing != .working, here.standing != .waiting else {
                links.append(name)
                continue
            }
            represented = item.handle
            at = max(at, DeskClock.parseISO(item.updatedAt) ?? .distantPast)
            priority = reading.priority
            move = reading.holder
            if reading.move == .closed { move = item.status == .canceled ? "Let go" : item.status.displayLabel }
            question = priority == .person ? item.blockedReason.trimmedNonEmpty ?? item.plainTitle : nil
            links.removeAll { $0 == "no linked watch" }
            let cause = reading.rest ?? reading.move.comesBack(MyQueue.entry(item), at: now, handoff: DeskWaitReading.handoff(root))
            let watch: String
            switch reading.move {
            case .event(.moment), .event(.cause): watch = priority == .busy ? "watched by " : ""
            case .other: watch = "no linked watch · "
            default: watch = ""
            }
            let words = cause ?? item.summary ?? item.plainTitle
            links.append(watch + name + " · " + AgentScreen.clip(words, 84))
        }
    }

    private static func short(_ id: String) -> String { String(id.prefix(8)) }

    static func titles(_ values: [Presence]) -> [String: String] {
        var result: [String: String] = [:]
        let words = values.compactMap { here -> (String, String)? in
            if let title = here.title?.trimmedNonEmpty, !["untitled", "new chat"].contains(title.lowercased()) {
                result[here.address] = AgentScreen.clip(title, 68)
                return nil
            }
            guard let request = here.request?.trimmedNonEmpty else {
                let place = here.folder.map { Told(URL(fileURLWithPath: $0).lastPathComponent).text + " " } ?? ""
                result[here.address] = AgentScreen.clip(place, 42) + short(here.session)
                return nil
            }
            return (here.address, request)
        }.sorted { $0.1 < $1.1 }
        for (i, (key, request)) in words.enumerated() {
            var shared = ""
            for neighbor in [i - 1, i + 1] where words.indices.contains(neighbor) {
                let prefix = request.commonPrefix(with: words[neighbor].1)
                if prefix.count > shared.count { shared = prefix }
            }
            let start = shared.count < 12 ? nil : shared.lastIndex(where: \.isWhitespace)
            let own = start.flatMap { String(request.dropFirst(shared.distance(from: shared.startIndex, to: $0))).trimmedNonEmpty }
            let title = shared == request ? AgentScreen.clip(request, 48) + " · " + String(key.suffix(8)) : own ?? request
            result[key] = AgentScreen.clip(title, 68)
        }
        return result
    }
}
