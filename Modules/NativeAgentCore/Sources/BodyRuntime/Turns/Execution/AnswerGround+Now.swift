import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AnswerGround+Now.swift` | The next turn hears changes and gaps in the files, Make pieces and pages its last answers read, never a verdict on an answer |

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
        var lines: [String] = [], moved: [AnswerGround] = []
        guard !previous.isEmpty else { return nil }
        if let looks = turn[SessionStory.Looks.self], looks.turnID == turn.id {
            for ask in previous.compactMap(\.last.ask) { looks.remember(ask, initial: true) }
        }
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
            if thing.session != nil { continue }
            do {
                if thing.name.hasPrefix("/") {
                    guard Presences.shown(to: turn) else {
                        if !lines.contains("File access unavailable") { lines.append("File access unavailable") }
                        continue
                    }
                    if full == nil { full = try await files.fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed }
                    let file = try await WorkLooks.file(thing.name, files: files, full: full == true, turn: turn)
                    if let version = one.last.pictureVersion {
                        guard let change = try WorkLooks.Picture.change(at: file, version: version, turn: turn) else { continue }
                        revisions[thing.name] = change
                        moved.append(one.last)
                        continue
                    }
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
            moved.append(one.last)
        }
        let (looks, notes) = await checks(moved, revisions: revisions, turn: turn)
        lines += notes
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
        var looks: [(String, WorkLooks.Look)] = [], notes: [String] = []
        var read: Set<String> = []
        do {
            for detail in try await ExperienceStore.at(turn.dataRoot).details(query) {
                guard let row = try? JSONValue.parse(detail.row).objectValue, let payload = row["payload"]?.objectValue,
                      let by = payload["receipt"]?.objectValue?["id"]?.stringValue, calls.contains(by) else { continue }
                do {
                    guard let source = WorkLooks.source(payload) else { continue }
                    if read.contains(source) { calls.remove(by); continue }
                    guard let look = try await WorkLooks.look(from: payload, account: row["actAccount"]?.objectValue ?? [:], ask: nil, turn: turn) else { continue }
                    if let ground = moved.first(where: { $0.by == by && $0.pictureVersion != nil }) {
                        guard let picture = look.picture, picture.version == ground.pictureVersion, ground.source == source else { continue }
                        if ground.thing.name.hasPrefix("/"), let change = revisions[ground.thing.name] {
                            notes.append(WorkLooks.Found.fresh(look, change: change))
                        } else { looks.append((by, look)) }
                    } else { looks.append((by, look)) }
                    calls.remove(by)
                    read.insert(source)
                } catch {
                    calls.remove(by)
                    let name = moved.first { $0.by == by }?.thing.name ?? "Earlier call"
                    notes.append(name + " unread: " + TurnTraceRedactor.redactText(error.localizedDescription))
                }
            }
        } catch { return ([], ["I couldn’t read the saved calls."]) }
        for one in moved where calls.contains(one.by) || !seen.contains(one.source ?? one.by) {
            let name = one.thing.name
            let revision = revisions[name].map { ", " + $0 } ?? ""
            notes.append(name + revision + " · not reread")
        }
        return (looks, notes)
    }
}
