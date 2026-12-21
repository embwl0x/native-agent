import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
import SenseCore
// Blueprint: | `AgentScreen+WorkEvidence.swift` | Check work owners, held receipts and admitted catalogs for the requested work page |

extension AgentWorld {
    enum IndependentCatalog: NativeAgentCore.TurnPart { static let unset = false }

    static func checkedWork(workspace: WorkspaceOperation, root: URL, audience: AgentScreen.WorkAudience,
                            now: Date, page: AgentScreen.WorkPage? = nil, opening: Bool = false) async -> AgentWorld {
        var world = AgentWorld()
        let sends = page?.ids("held")
        if sends?.isEmpty != true {
            do { world.exchanges = try HeldSends(dataRoot: root).work(includingQuestions: !audience.limited, sends: sends) }
            catch { world.failures["held"] = error.localizedDescription }
            if !opening, world.exchanges?.rows.contains(where: { $0.owed && $0.sent.map(audience.allows) == true }) == true {
                do { world.records = try workspace.ports.conversations.records(dataRoot: root, locked: false) }
                catch { world.failures["deliveries"] = error.localizedDescription }
            }
        }
        let jobs = page?.ids("job")
        let links = page?.ids("session").isEmpty == false
        if jobs?.isEmpty != true || links {
            do {
                world.work = try workspace.jobs.glances()
                if let jobs, !links { world.work.removeAll { !jobs.contains($0.id) } }
            } catch { world.failures["work"] = error.localizedDescription }
        }
        if page?.ids("desk").isEmpty != true || world.work.contains(where: { $0.desk != nil && jobs?.contains($0.id) == true }) {
            do {
                let desk = try await DeskStore(dataRoot: root).readCirculation(at: now, locked: true)
                world.take(desk, now: now)
            } catch { world.failures["desk"] = error.localizedDescription }
        }
        guard !audience.limited else { return world }
        if let page {
            guard page.catalogs else { return world }
        } else {
            do { world.repairs = try await ExperienceStore.at(root).projection() }
            catch { world.failures["repairs"] = error.localizedDescription }
        }
        guard !workspace.previewing, let turn = workspace.turn, turn.doorPreview == nil, let read = workspace.readWorkCatalog,
              !turn.fileAccessCeiling.noPathfulReads, turn.fileAccessCeiling.invalidMode == nil else { return world }
        for name in ["claude.worklog", "codex.sessions", "claude.sessions"] {
            guard !Task.isCancelled, !turn.untrustedSteering else { break }
            do {
                let arguments: JSONValue = .object(["limit": .int(name == "claude.worklog" ? 3 : 4)])
                let reply = try await read(["action": .string(name), "args": arguments])
                world.catalogs[name] = CanonicalToolNameDispatcher.actionResult(reply, action: name)
            } catch { world.failures[name] = error.localizedDescription }
        }
        return world
    }
}

extension AgentScreen.WorkReading {
    mutating func catalogs(_ world: AgentWorld) {
        for name in ["claude.worklog", "codex.sessions", "claude.sessions"] {
            guard let response = world.catalogs[name] else { continue }
            guard let result = response.objectValue else { gaps.append(name + " unreadable response"); continue }
            let log = name == "claude.worklog"
            let status = result["status"]?.stringValue
            guard status == "ok" || status == "partial", let entries = result[log ? "entries" : "sessions"]?.arrayValue else {
                gaps.append(name + " " + AgentScreen.clip(result["reason"]?.stringValue ?? status ?? "unavailable", 48))
                continue
            }
            if status == "partial" { gaps.append(name + " skipped sources") }
            if result["next_cursor"]?.nonblankString != nil { gaps.append(name + " beyond first page") }
            if log { gaps.append("worklog outside newest three in 64 KiB tail") }
            let peerSource = result["untrusted_remote_data"] == .bool(true) ? result["agent"]?.nonblankString : nil
            for entry in entries {
                guard let row = entry.objectValue else { gaps.append(name + " invalid row"); continue }
                if log {
                    guard let time = row["time"]?.stringValue, let at = NativeTimestampFormat.parseISO8601FractionalFirst(time),
                          let summary = row["summary"]?.stringValue else { gaps.append("worklog entry"); continue }
                    let words = AgentConversationView.lead(summary, limit: 180)
                    let lead = AgentScreen.clip(words, max(2, words.utf8.count + 1))
                    let mark = AgentScreen.Mark(fp: SHA256Hex.of(utf8: summary), line: "reported", at: at.timeIntervalSince1970)
                    add("log:" + time, mark, .observed, "Claude reported · unverified · " + lead,
                        "claude.worklog {time:\"\(time)\"}", peerSource: peerSource)
                    continue
                }
                let codex = name == "codex.sessions"
                let field = codex ? "thread" : "session"
                guard let id = CodexSessions.identifier(row[field]), let agent = result["agent"]?.stringValue else {
                    gaps.append(name + " unidentified session")
                    continue
                }
                let title = AgentScreen.clip(row["title"]?.nonblankString ?? "untitled", 72)
                let state = AgentScreen.clip(row[codex ? "runtime" : "state"]?.stringValue ?? "unknown", 48)
                let when = row["updated_at"]?.exactIntegerValue
                let seconds: Double? = when.map { Double($0) / (codex ? 1.0 : 1000.0) }
                let at = seconds.flatMap { (0.0...Date.distantFuture.timeIntervalSince1970).contains($0) ? $0 : nil }
                    ?? Date.distantPast.timeIntervalSince1970
                let action = row["needs_action"] == .bool(true)
                let facts = [state, title, action ? "needs action" : ""]
                let mark = AgentScreen.Mark(fp: SHA256Hex.of(utf8: facts.joined(separator: "\u{0}")), line: state, at: at)
                let links = world.work.filter { $0.agent == agent && $0.session == id && $0.working }
                let link = links.count == 1 ? " · session of " + links[0].id : " · holder unknown"
                let read = codex ? "codex.read {agent:\"\(agent)\", thread:\"\(id)\"}" : "claude.read {session:\"\(id)\"}"
                let lead = (codex ? "Codex" : "Claude") + " · " + state + (action ? " · review indicated by session" : "") + " · " + title
                add("session:" + agent + ":" + id, mark, .observed, lead, read, detail: link, peerSource: peerSource)
            }
        }
    }
}
