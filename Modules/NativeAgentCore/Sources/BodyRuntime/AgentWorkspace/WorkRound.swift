import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `WorkRound.swift` | How a round of a piece of work ended, read from its own acts: it made something, or what came back to it has not been looked at yet, it was a fresh look, what it set going is still running, or it landed nothing, with the outputs it promised and what it looked at; and what a turn that closes aimed work says it has seen of it, in its answer and on the Desk row: what it made itself and whether it opened that after, and what nobody has opened as it stands |

enum WorkRound {
    static func read(_ session: String, turn known: String?, as kind: Kind?, stopped: Bool, halt: String? = nil,
                     silent: Bool = false, dataRoot: URL) async -> DeskRound {
        do {
            var turn = known
            if turn == nil { turn = try await last(session, dataRoot: dataRoot) }
            guard let turn else { return DeskRound(stopped ? .stopped : .nothing) }
            let acts = try await Self.acts(turn, session: session, dataRoot: dataRoot), handle = WorkConversation.handle(session)
            let item = try await DeskStore(dataRoot: dataRoot).liveState().items.first { $0.handle == handle }
            let made = try await result(item, turn: turn, session: session, acts: acts, looking: kind == .look, dataRoot: dataRoot)
            let seen = made.seen
            if stopped { return made.stopped() }
            if made.outcome == .made { return made }
            let running = try await behind(session, dataRoot: dataRoot)
            guard running.isEmpty else { return DeskRound(.behind, behind: running.prefix(3).joined(separator: ", "), seen: seen) }
            if silent, halt == nil {
                var reads = MemoryManagerAct.reads(in: acts).filter { thing in
                    if let id = thing.session { return id != session }
                    guard thing.name.hasPrefix("/"), !thing.isScratch,
                          !thing.name.hasPrefix(dataRoot.standardizedFileURL.path + "/") else { return false }
                    if DeskThing.file(URL(fileURLWithPath: thing.name)) != nil { return true }
                    return !thing.absent && thing.revision != nil && (try? DeskThing.missing(thing.name)) != nil
                }
                for thing in item?.round?.reads ?? [] where thing.name.hasPrefix("/") && !reads.contains(where: { $0.name == thing.name }) {
                    let url = URL(fileURLWithPath: thing.name)
                    if VerifiedImageRead.isImagePath(url), let now = DeskThing.file(url) { reads.append(now) }
                }
                return DeskRound(.nothing, seen: seen, quietTurn: turn, reads: reads)
            }
            if kind == .look, halt == nil { return DeskRound(.looked, seen: seen) }
            let unseen = kind != nil && item?.opensLook == true || kind == .result && item?.round?.outcome == .behind
            return unseen && halt == nil ? DeskRound(.made, seen: seen) : DeskRound(.nothing, behind: halt, seen: seen)
        } catch {
            nativeLog("[work] what a round on %@ did could not be read: %@", session, error.localizedDescription)
            return stopped ? DeskRound(.stopped) : DeskRound(.nothing, behind: "What my last round did could not be read")
        }
    }

    static func result(_ item: DeskItem?, turn: String, session: String, acts: [MemoryManagerAct], looking: Bool, dataRoot: URL) async throws -> DeskRound {
        let words = [item?.step?.words, item?.aim?.met, item?.aim?.against].compactMap { $0 }.joined(separator: "\n")
        let work = MemoryManagerAct.made(in: acts, promisedBy: words)
        let outputs = MemoryManagerAct.outputs(in: acts, promisedBy: words)
        let seen = MemoryManagerAct.checks(in: acts, for: item, outputs: outputs, newest: work.newest)
        let left = try await looking && work.count == 0 ? nil : Self.left(item, turn: turn, session: session, acts: acts, outputs: outputs, dataRoot: dataRoot)
        return DeskRound(work.count > 0 || left != nil ? .made : .nothing, newest: work.newest, left: left, outputs: outputs, seen: seen)
    }

    static func sight(_ handle: String, subtree: Bool = false, turn: Turn) async -> [String: DeskSight] {
        if case .tap? = turn.personAct?.by { return [:] }
        do {
            let state = try await DeskStore(dataRoot: turn.dataRoot).liveState()
            guard let root = state.items.first(where: { $0.handle == handle }) else { return [:] }
            let aimed = ([root] + (subtree ? DeskStore.descendants(of: handle, in: state) : [])).filter { !$0.status.isTerminal && $0.takesRounds }
            guard !aimed.isEmpty else { return [:] }
            let session = turn.verifiedSessionID ?? turn.session ?? ""
            let done = try await acts(turn.id, session: session, dataRoot: turn.dataRoot)
            var told: [String: DeskSight] = [:]
            for item in aimed {
                do {
                    let sight = try await MemoryManagerAct.sight(of: item, by: done, turn: turn.id, inItsOwn: session == item.workSession, dataRoot: turn.dataRoot)
                    told[item.handle] = DeskSight(words(sight, dataRoot: turn.dataRoot), read: item.isPursuit ? sight.chosenRead : nil)
                } catch {
                    told[item.handle] = DeskSight("I couldn't establish which versions I opened.")
                    nativeLog("[work] sight of %@ could not be read: %@", item.handle, error.localizedDescription)
                }
            }
            return told
        } catch {
            nativeLog("[work] what a turn that closed %@ made and opened could not be read: %@", handle, error.localizedDescription)
            return [handle: DeskSight("What this turn made and opened could not be read, so whether anyone has looked at it is not known.")]
        }
    }

    private static func words(_ sight: MemoryManagerAct.Sight, dataRoot: URL) -> String? {
        func names(_ things: [DeskThing]) -> String {
            let shown = things.prefix(3).map { plain($0, dataRoot: dataRoot) }
            return shown.joined(separator: ", ") + (things.count > 3 ? " and \(things.count - 3) more" : "")
        }
        func them(_ things: [DeskThing]) -> String { things.count == 1 ? "it" : "them" }
        var said: [String] = []
        if !sight.made.isEmpty { said.append("I closed it in the same turn that made \(names(sight.made)), and have not opened \(them(sight.made)) since.") }
        else if !sight.opened.isEmpty { said.append("I closed it in the same turn that made \(names(sight.opened)), and opened \(them(sight.opened)) after.") }
        if !sight.unseen.isEmpty { said.append("I have no recorded look at \(names(sight.unseen)) as it stands.") }
        if let gone = sight.gone { said.append("Its chosen \(gone.called)" + (gone.name == nil ? "." : " is gone from Make.")) }
        switch sight.bare {
        case .made?: said.append("I closed it in the same turn that did its work, and have not looked at it since.")
        case .unlooked?: said.append("I closed it without looking at anything in this turn.")
        case nil: break
        }
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    private static func plain(_ thing: DeskThing, dataRoot: URL) -> String {
        if let ref = DeskThing.madeRef(thing.name), let version = thing.revision,
           let named = try? DeskChoice.made(ref: ref, version: Int(clamping: version)).standing(in: dataRoot) { return named.called }
        return thing.name.hasPrefix("/") ? "“" + (thing.name as NSString).lastPathComponent + "”" : thing.name
    }

    static func look(_ thing: DeskThing, dataRoot: URL) -> String {
        func files(_ action: String, _ path: String) -> String {
            ToolFailureError.call("app", ["action": .string(action), "args": .object(["path": .string(path)])])
        }
        if thing.absent { return thing.name + " gone, " + files("files.list", (thing.name as NSString).deletingLastPathComponent) }
        if thing.name.hasPrefix("/") {
            return files(DeskThing.folder(URL(fileURLWithPath: thing.name)) == nil ? "files.read" : "files.list", thing.name)
        }
        if let ref = DeskThing.madeRef(thing.name), let n = thing.revision {
            let studio = MakeStudio(dataRoot: dataRoot)
            guard let version = (try? studio.readMeta(ref))?.made(Int(clamping: n)) else { return "\(ref)@\(n) unavailable" }
            let address = version.evidenceAddress(ref).map { "evidence:\"\($0)\"" } ?? "\(ref)@\(n)"
            return address + ", " + files("files.read", studio.url(ref, version).path)
        }
        guard case .page(let page, item: let item?)? = FaceLink(thing.name) else { return thing.name }
        return ToolFailureError.call("app", ["page": .string(page), "item": .string(item)])
    }

    static func acts(_ turn: String, session: String, dataRoot: URL) async throws -> [MemoryManagerAct] {
        try await (TurnTraceContext.bus ?? .shared).flush(turnId: turn)
        return try await MemoryManagerAct.acts(of: turn, session: session, surface: "chat", dataRoot: dataRoot)
    }

    private static func behind(_ session: String, dataRoot: URL) async throws -> [String] {
        let sends = try HeldSends(dataRoot: dataRoot).work().rows.filter { $0.awaited && $0.sent?.scope == session }.compactMap { $0.sent?.name }
        return try jobs(session, dataRoot: dataRoot) + sends + (await BodyCommands.shared.running(in: session, dataRoot: dataRoot))
    }

    private static func jobs(_ session: String, dataRoot: URL) throws -> [String] {
        try AgentJobStore(dataRoot: dataRoot).jobs().filter { !$0.state.isTerminal && WorkConversation.gave($0, in: session) }.map(\.name)
    }

    static func runs(_ session: String, dataRoot: URL) async -> Bool {
        if (try? jobs(session, dataRoot: dataRoot).isEmpty) == false { return true }
        return await !BodyCommands.shared.running(in: session, dataRoot: dataRoot).isEmpty
    }

    static func last(_ session: String, dataRoot: URL) async throws -> String? {
        var query = ExperienceStore.DetailQuery(sources: [TurnTracePersistLane.source], kinds: ["tool.dispatch"], limit: 1, newestFirst: true)
        query.conversation = session
        return try await ExperienceStore.at(dataRoot).details(query).first?.subject
    }
}
