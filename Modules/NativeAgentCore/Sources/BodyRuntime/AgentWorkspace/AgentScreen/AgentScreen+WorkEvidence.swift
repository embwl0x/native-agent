import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
import SenseCore
// Blueprint: | `AgentScreen+WorkEvidence.swift` | Check work owners, held receipts and, for the requested work page, where the other agents' sessions stand and what the newest worklog lines say |

extension AgentWorld {
    static func readSends(into world: inout AgentWorld, workspace: WorkspaceOperation, root: URL, audience: AgentScreen.WorkAudience,
                          sends: [String]? = nil, opening: Bool = false) {
        if sends?.isEmpty != true {
            do { world.exchanges = try HeldSends(dataRoot: root).work(sends: sends) }
            catch { world.failures["held"] = error.localizedDescription }
            if !opening, world.exchanges?.rows.contains(where: { $0.awaited && $0.sent.map(audience.allows) == true }) == true {
                do { world.records = try workspace.ports.conversations.records(dataRoot: root, locked: false) }
                catch { world.failures["deliveries"] = error.localizedDescription }
            }
        }
    }

    static func checkedWork(workspace: WorkspaceOperation, root: URL, audience: AgentScreen.WorkAudience,
                            now: Date, page: AgentScreen.WorkPage? = nil, opening: Bool = false) async -> AgentWorld {
        var world = AgentWorld()
        readSends(into: &world, workspace: workspace, root: root, audience: audience, sends: page?.ids("held"), opening: opening)
        var commissions: [AgentJob]?
        let jobs = page?.ids("job")
        let links = page?.ids("session").isEmpty == false
        if jobs?.isEmpty != true || links {
            do {
                let given = try workspace.jobs.jobs()
                commissions = given
                world.work = given.map(AgentScreen.JobGlance.init)
                if let jobs, !links { world.work.removeAll { !jobs.contains($0.id) } }
            } catch { world.failures["work"] = error.localizedDescription }
        }
        if links || page?.ids("desk").isEmpty != true || world.work.contains(where: { $0.desk != nil && jobs?.contains($0.id) == true }) {
            do {
                let desk = try await DeskStore(dataRoot: root).readCirculation(at: now)
                world.take(desk, now: now)
            } catch { world.failures["desk"] = error.localizedDescription }
        }
        guard !audience.limited, !opening else { return world }
        if let page {
            guard page.others else { return world }
        } else {
            world.faults = await Faults.now(root)
        }
        guard !workspace.previewing, let turn = workspace.turn, turn.doorPreview == nil, Presences.shown(to: turn) else { return world }
        world.lastVisit = OwedAsk.lastVisit(turn)
        world.waiting = await WaitingList.at(root).current().face
        let owner = Presences.at(root)
        let reading = await owner.work()
        if let commissions {
            let sources = ClaudeSessions.Sources(home: InstallPaths.current.home, root: root, turn: turn)
            do { world.presences = try await owner.summarizing(reading, sources: sources, jobs: commissions) }
            catch { world.failures["sessions"] = error.localizedDescription }
        } else { world.presences = reading }
        if let current = world.presences {
            world.presences = Presences.includingChats(current, root: root, excluding: turn.verifiedSessionID)
        }
        do { world.worklog = try await AgentConversationView.claudeWorklog(dataRoot: root, input: ["limit": .int(3)]) }
        catch { world.failures["worklog"] = error.localizedDescription }
        return world
    }
}

extension AgentScreen.WorkReading {
    mutating func others(_ world: AgentWorld) -> DeskLinks {
        var linked = DeskLinks()
        if let reading = world.presences {
            if !opening { gaps += reading.unread.keys.sorted().map { $0 + " sessions unavailable" } }
            let asks = OwedAsk.read(reading, world: world, root: root, now: now)
            for ask in asks {
                let here = ask.here
                if opening && (ask.group || ask.priority == .observed || (here.known != .chat && !PeerTrust.ownerTrusts(here.agent, dataRoot: root))) { continue }
                let identity = ask.identity, detail = ask.detail
                let lead = opening ? AgentScreen.clip(ask.lead, 88) : ask.lead
                let facts: [String] = opening ? [lead] : ["progress", here.ask, here.exchange.reply, lead, identity, detail].compactMap { $0 }
                let mark = AgentScreen.Mark(fp: SHA256Hex.of(utf8: facts.joined(separator: "\u{0}")), line: ask.move,
                                            at: ask.at.timeIntervalSince1970)
                if !world.includeDesk { linked.related.formUnion(ask.related) }
                if add((opening ? "headline:" : "session:") + ask.key, mark, ask.priority, lead, here.read, detail: detail, identity: identity,
                       peerSource: here.known == .chat ? nil : here.agent, program: ask.group,
                       moving: here.standing == .working && !ask.group ? underway(here.name, ask.title, at: here.agent + "/" + here.session, since: here.since, doing: here.doing) : nil), let handle = ask.represented {
                    linked.represented.insert(handle)
                }
            }
        }
        if !opening { reports(world) }
        return linked
    }

    private mutating func reports(_ world: AgentWorld) {
        if world.failures["worklog"] != nil { gaps.append("worklog unavailable") }
        guard let result = world.worklog?.objectValue, result["reason"] != .string("no_worklog") else { return }
        guard result["status"] == .string("ok"), let entries = result["entries"]?.arrayValue else {
            gaps.append("worklog " + AgentScreen.clip(result["reason"]?.stringValue ?? result["status"]?.stringValue ?? "unavailable", 48))
            return
        }
        gaps.append("worklog outside newest three in 64 KiB tail")
        for entry in entries.compactMap(\.objectValue) {
            guard let time = entry["time"]?.stringValue, let at = NativeTimestampFormat.parseISO8601FractionalFirst(time),
                  let summary = entry["summary"]?.stringValue else { gaps.append("worklog entry"); continue }
            let words = AgentConversationView.lead(summary, limit: 180)
            let lead = AgentScreen.clip(words, max(2, words.utf8.count + 1))
            let mark = AgentScreen.Mark(fp: SHA256Hex.of(utf8: summary), line: "reported", at: at.timeIntervalSince1970)
            add("log:" + time, mark, .observed, "Claude reported · unverified · " + lead,
                "claude.worklog {time:\"\(time)\"}", peerSource: result["agent"]?.nonblankString)
        }
    }
}
