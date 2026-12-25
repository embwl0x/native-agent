import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import DeskCore
// Blueprint: | `WorkGiven+Now.swift` | The current work of other agents and helpers, from the same evidence and acknowledged rows as Ongoing work, optionally in one project |

extension WorkGiven {
    struct Now: DoorAnswer {
        let now: [String]
        let gaps: [String]?
        let nextOffset: Int?
        let untrustedRemoteData: Bool
    }

    @concurrent static func now(workspace: WorkspaceOperation, audience: AgentScreen.WorkAudience, turn: Turn, root: URL, surface: String,
                                agent: String?, input: DelegationStatusArgs, files: Bool) async throws -> JSONValue {
        var gaps: [String] = []
        let place: Projects.Place?
        if let name = input.project {
            guard files else { throw JobRefusal("I need Full Mac file access to look across projects.") }
            let catalog = try await Projects.catalog(dataRoot: root, turn: turn, name: name, surface: surface)
            gaps += catalog.gaps.sorted()
            let places = catalog.places
            guard places.count == 1 else {
                throw JobRefusal(places.isEmpty ? "I couldn’t find that project in the places I could read." : "I know several projects by that name. Use the full path.")
            }
            place = places[0]
        } else { place = nil }
        func matches(_ path: String?) -> Bool {
            guard let place else { return true }
            return path.map { place.contains(URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path) } == true
        }

        var world = AgentWorld()
        var sessions = await Presences.at(root).work()
        sessions.presences.removeAll { (agent != nil && $0.agent != agent) || !matches($0.folder) }
        let jobs: [AgentJob]
        do { jobs = try workspace.jobs.jobs() }
        catch { jobs = []; world.failures["work"] = error.localizedDescription }
        let sources = ClaudeSessions.Sources(home: InstallPaths.current.home, root: root, turn: turn)
        sessions = try await Presences.at(root).summarizing(sessions, sources: sources, jobs: jobs)
        let relevant = jobs.filter { job in
            guard agent == nil || job.agent == agent else { return false }
            if let folder = job.place?.path ?? job.sessionFolder { return matches(folder) }
            if let destination = job.destination, let place { return destination.address(in: place) != nil }
            let commission = Presence.Commission(job)
            return place == nil || sessions.presences.contains(where: commission.holds)
        }
        world.work = relevant.map(AgentScreen.JobGlance.init)
        let personal = !AgentScreen.WorkAudience(workspace, scope: turn.verifiedSessionID, root: root).limited
        world.includeDesk = personal && place == nil && agent == nil
        if personal {
            world.lastVisit = OwedAsk.lastVisit(turn)
            if place == nil, agent == nil || agent == AgentJob.own {
                sessions = Presences.includingChats(sessions, root: root, excluding: turn.verifiedSessionID)
                world.waiting = await WaitingList.at(root).current().face
            }
        }
        if personal || world.work.contains(where: { $0.desk != nil }) {
            do {
                let desk = try await DeskStore(dataRoot: root).readCirculation(at: Date())
                world.take(desk, now: Date())
            }
            catch { world.failures["desk"] = error.localizedDescription }
        }
        if place == nil {
            AgentWorld.readSends(into: &world, workspace: workspace, root: root, audience: audience)
            if let agent {
                world.exchanges?.rows.removeAll { $0.sent?.contact != agent }
                world.exchanges?.scoped = true
            }
        }
        if world.failures["deliveries"] != nil { gaps.append("Delivery receipts unavailable") }
        do {
            let contacts = try AgentPeerStore(dataRoot: root).list().filter {
                $0.transport == .mcpHost && $0.ability == nil && $0.unavailableAt == nil && $0.recipeID == "antigravity-cli"
                    && (agent == nil || agent == "peer:" + $0.id)
            }
            if !contacts.isEmpty {
                guard contacts.count == 1, files else { throw JobRefusal("I need one connected Antigravity and Full Mac file access for saved summaries.") }
                sessions.presences += try Presences.summaries(contacts[0], sources: sources, place: place)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { gaps.append("Saved sessions unavailable. " + error.localizedDescription) }
        world.linkDesk = personal
        world.presences = sessions
        let now = Date(), seen = AgentScreen.lastSeen(root)
        let work = AgentScreen.WorkReading(world: world, audience: audience, now: now, root: root, seen: seen)
        gaps += work.gaps
        let offset = max(0, input.offset ?? 0)
        let limit = turn.reach.rows(input.limit, usual: 8, most: 12)
        func rank(_ row: AgentScreen.WorkMatter) -> Int {
            if row.program { return 6 }
            switch row.priority {
            case .person: return 0
            case _ where row.moving != nil: return 1
            case .decision, .slipping: return 2
            case .other, .busy: return 3
            case .mine, .returned: return 4
            case .observed: return 5
            }
        }
        let rows = work.rows.sorted {
            if rank($0) != rank($1) { return rank($0) < rank($1) }
            if $0.priority == .person, $1.priority == .person { return ($0.mark.at, $0.key) < ($1.mark.at, $1.key) }
            return ($0.mark.at, $0.key) > ($1.mark.at, $1.key)
        }
        var offered: [AgentScreen.WorkRow] = []
        for var row in rows.dropFirst(offset).prefix(limit) {
            try Task.checkCancellation()
            if let peer = row.peerSource, !PeerTrust.ownerTrusts(peer, dataRoot: root) {
                turn.peerSteering?.mark(dataRoot: root, peer: peer)
            }
            let moved = row.previous.map { $0.at < row.mark.at } == true
            let short = !row.changed && !row.needsLook && !moved
            if !short {
                if let job = relevant.first(where: { row.key == audience.prefix + "job:" + $0.id }) {
                    row.detail += progress(job, root: root, turn: turn)
                } else if let send = row.send, let ask = HeldSends(dataRoot: root).question(send) {
                    row.detail += " · asked " + AgentScreen.clip(ask, 100)
                }
            }
            let text = row.line(now, short: short) + (short && row.key.hasPrefix(audience.prefix + "session:") ? row.identity + " · " + row.read : "")
            offered.append(.init(key: row.key, mark: row.mark, text: text))
        }
        if turn.doorPreview == nil, seen?.problem == nil { turn[AgentScreen.WorkDelivery.self]?.offer(offered) }
        let next = rows.count - offset > offered.count ? offset + offered.count : nil
        let result = Now(now: offered.map(\.text), gaps: gaps.isEmpty ? nil : gaps, nextOffset: next, untrustedRemoteData: true)
        return try result.answer(status: gaps.isEmpty ? "ok" : "partial")
    }

    private static func progress(_ job: AgentJob, root: URL, turn: Turn) -> String {
        let entry = AgentJobs.view(job, jobs: nil, dataRoot: root, reading: turn)
        var parts: [String] = []
        if let needs = entry.needs { parts.append("asks " + Told(needs.subject ?? needs.title).text) }
        if let said = entry.report?.text ?? entry.agentNote?.text ?? entry.workingNote ?? entry.progress {
            parts.append(AgentScreen.clip(Told(said).text, 180))
        }
        if let first = entry.deliverables?.first { parts.append("made " + Told(first.path).text) }
        if let check = entry.check { parts.append("check " + check.verdict) }
        return parts.isEmpty ? "" : " · " + AgentScreen.clip(parts.joined(separator: " · "), 340)
    }
}
