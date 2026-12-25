import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AnswerGround+Now.swift` | The next turn hears changes and gaps in individual reads, when a page was read and which other session ended, never a verdict on an answer |

extension AnswerGround {
    static func open(surface: String, session: String?, tools: any ToolDispatchClient, turn: Turn, work: ChatTurnWork) -> Task<String?, Never>? {
        guard turn.doorPreview == nil, turn.partID == nil, !turn.untrustedSteering, !turn.looksFresh, let session, WorkConversation.handle(session) == nil,
              TurnRunner.isUsersTurn(surface: surface, sessionId: session, dataRoot: turn.dataRoot, turn: turn) else { return nil }
        return Task { await brought(to: turn, in: session, surface: surface, tools: tools, work: work) }
    }

    @concurrent private static func brought(to turn: Turn, in session: String, surface: String, tools: any ToolDispatchClient,
                                            work: ChatTurnWork) async -> String? {
        let root = turn.dataRoot
        let previous: [Held]
        do { previous = try await held(in: session, before: turn, dataRoot: root) }
        catch { return Task.isCancelled ? nil : "[I couldn’t read the earlier observations.]" }
        var lines: [String] = [], moved: [AnswerGround] = [], ends: [String: Date] = [:]
        guard !previous.isEmpty else { return nil }
        let files = ToolDispatcher(dataRoot: root)
        var full: Bool?
        var revisions: [String: String] = [:]
        for one in previous {
            guard !Task.isCancelled else { return nil }
            let thing = one.last.thing
            if thing.isWebPage {
                if one.recent, let at = one.ground.thing.moment { lines.append("web.read " + thing.name + ", read " + when(at, at: Date())) }
                continue
            }
            if let other = thing.session {
                switch await Presences.at(root).stand(of: other) {
                case .stopped(let at)?:
                    guard !thing.holds(at) else { continue }
                    ends[other] = at
                case .running(let changed?)?:
                    guard one.near, thing.moment.map({ changed >= $0 }) ?? true else { continue }
                default: guard one.near else { continue }
                }
            } else {
                do {
                    if thing.name.hasPrefix("/") {
                        guard Presences.shown(to: turn) else {
                            if !lines.contains("File access unavailable") { lines.append("File access unavailable") }
                            continue
                        }
                        if full == nil { full = try await files.fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed }
                        if full != true || turn.fileAccessCeiling.workspace { _ = try await files.resolveTrustedFilePath(turn: turn, thing.name) }
                        try files.requireNonSensitiveReadPath(turn: turn, URL(fileURLWithPath: thing.name), tool: "read_file")
                    }
                    let now = try DeskThing.standing(thing.name, in: root)
                    guard now.absent || now.revision != nil else {
                        lines.append(thing.name + " revision unknown")
                        continue
                    }
                    if thing.absent == now.absent, now.absent || now.revision == thing.revision { continue }
                    if now.absent { revisions[thing.name] = "absent" }
                    else if thing.name.hasPrefix("/"), let date = now.moment { revisions[thing.name] = "modified " + when(date, at: Date()) }
                    else if let version = now.revision { revisions[thing.name] = "version \(version)" }
                } catch {
                    lines.append("I couldn’t check " + thing.name)
                    continue
                }
            }
            moved.append(one.last)
        }
        let presences: [Presence] = ends.isEmpty ? [] : await Presences.at(root).known().presences
        for one in moved {
            guard let id = one.thing.session, let at = ends[id] else { continue }
            let here = presences.first { $0.session == id && $0.stopped == at }
            let event = here?.stop?.rawValue ?? "updated"
            lines.append("Session " + id + " " + event + " " + when(at, at: Date()))
        }
        let (looks, gaps) = await checks(moved, revisions: revisions, turn: turn)
        lines += gaps
        let found = await withTaskGroup(of: (String, WorkLooks.Found).self) { group in
            for (by, look) in looks {
                group.addTask { (by, await WorkLooks.repeated(look, surface: surface, tools: tools, turn: turn, work: work)) }
            }
            return await group.reduce(into: [String: WorkLooks.Found]()) { $0[$1.0] = $1.1 }
        }
        guard !Task.isCancelled, !turn.untrustedSteering else { return nil }
        for (by, look) in looks {
            if let line = found[by]?.line(look, turn: turn, surface: surface, changesOnly: true) { lines.append(line) }
        }
        guard !lines.isEmpty else { return nil }
        tell(moved, ended: ends, surface: surface, turn: turn)
        return "[Evidence only\n" + EvidenceFrame.quoted(lines.joined(separator: "\n")) + "]"
    }

    static func when(_ date: Date, at now: Date) -> String {
        (Calendar.current.isDate(date, inSameDayAs: now) ? "at " : "on ") + NamedThing.moment(date, at: now)
    }

    private static func checks(_ moved: [AnswerGround], revisions: [String: String], turn: Turn) async -> ([(String, WorkLooks.Look)], [String]) {
        var calls: Set<String> = [], seen: Set<String> = []
        for one in moved {
            guard seen.insert(one.source ?? one.by).inserted else { continue }
            calls.insert(one.by)
            if calls.count == WorkLooks.most { break }
        }
        guard !calls.isEmpty else { return ([], []) }
        var query = ExperienceStore.DetailQuery(sources: [TurnTracePersistLane.source], kinds: ["tool.dispatch"], newestFirst: true)
        query.closingDispatchIDs = calls
        var looks: [(String, WorkLooks.Look)] = [], gaps: [String] = []
        var read: Set<String> = []
        do {
            for detail in try await ExperienceStore.at(turn.dataRoot).details(query) {
                guard let payload = try? JSONValue.parse(detail.row).objectValue?["payload"]?.objectValue,
                      let by = payload["receipt"]?.objectValue?["id"]?.stringValue, calls.contains(by) else { continue }
                do {
                    guard let source = WorkLooks.source(payload) else { continue }
                    if read.contains(source) { calls.remove(by); continue }
                    guard let look = try await WorkLooks.look(from: payload, turn: turn) else { continue }
                    calls.remove(by)
                    read.insert(source)
                    looks.append((by, look))
                } catch {
                    calls.remove(by)
                    let name = moved.first { $0.by == by }?.thing.name ?? "Earlier call"
                    gaps.append(name + " unread: " + TurnTraceRedactor.redactText(error.localizedDescription))
                }
            }
        } catch { return ([], ["I couldn’t read the saved calls."]) }
        for one in moved where calls.contains(one.by) || !seen.contains(one.source ?? one.by) {
            let name = one.thing.name
            let revision = revisions[name].map { ", " + $0 } ?? ""
            gaps.append(name + revision + " · not reread")
        }
        return (looks, gaps)
    }
}
