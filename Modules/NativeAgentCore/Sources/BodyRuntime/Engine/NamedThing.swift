import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NamedThing.swift` | `NamedThing`: what the user's words name while they write, told only to the window they write in: an agent, a made piece, an open Desk item or a file open in a view, met by its own name said whole. One thing named is read as it stands now (`NativeAgentEngine.named(in:)`); two, or none, is nothing |

struct NamedThing: Sendable {
    enum Thing: Sendable, Hashable { case agent(String), piece(String), desk(String), file(String) }

    let thing: Thing
    let title: String
    let names: [String]

    init(_ thing: Thing, _ title: String, also names: [String] = []) {
        self.thing = thing
        self.title = title
        self.names = [title] + names
    }

    static func only(_ things: [NamedThing], in words: String) -> (one: NamedThing, name: String)? {
        let met = things.flatMap { one in one.names.flatMap { words.ranges(naming: $0) }.map { (one: one, at: $0) } }
        let whole = met.filter { inner in
            !met.contains { $0.at != inner.at && $0.at.lowerBound <= inner.at.lowerBound && $0.at.upperBound >= inner.at.upperBound }
        }
        guard Set(whole.map { $0.one.thing }).count == 1, let first = whole.first else { return nil }
        return (first.one, String(words[first.at]))
    }

    static func moment(_ date: Date, at now: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(date, inSameDayAs: now) { return time }
        if now.timeIntervalSince(date) < 6 * 86_400 { return date.formatted(.dateTime.weekday(.wide)) + " at " + time }
        return date.formatted(.dateTime.month(.abbreviated).day()) + " at " + time
    }
}

extension NativeAgentEngine {
    @concurrent func named(in words: String) async -> NamedThingFace? {
        guard !words.isEmpty, let (one, name) = NamedThing.only(await nameable(), in: words) else { return nil }
        let now = Date(), title = PartFace.oneLine(WorkOverviewRead.safe(one.title), limit: 80)
        switch one.thing {
        case .agent(let id):
            let (line, waits) = await standing(ofAgent: id, name: title, at: now)
            return NamedThingFace(name: name, line: line, link: "page:home/agent/" + id, waits: waits)
        case .piece(let ref):
            guard let version = await MainActor.run(body: { EngineFaceWorkProjection.shelfFace(make).versions.last { $0.reference == ref } }) else { return nil }
            let made = version.date.map { ", made " + NamedThing.moment($0, at: now) } ?? ""
            return NamedThingFace(name: name, line: title + " · version " + version.version + made, link: PageFaceKey.madeLink(ref), piece: version)
        case .desk(let handle):
            let (item, out) = await MainActor.run { (desk.page.items.first { $0.handle == handle }, self.out.out.items.first { $0.id == handle }) }
            guard let item, !item.status.isTerminal else { return nil }
            let stands = out?.stands ?? PartFace.oneLine(WorkOverviewRead.safe(item.stateWords), limit: 80)
            return NamedThingFace(name: name, line: title + " · " + stands, link: "page:desk/" + handle, waits: out?.waits == true)
        case .file(let path):
            let changed = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
            return NamedThingFace(name: name, line: title + " · open here" + (changed.map { ", changed " + NamedThing.moment($0, at: now) } ?? ""),
                                  link: "file:" + path)
        }
    }

    private func nameable() async -> [NamedThing] {
        let agents = ((try? AgentPeerStore(dataRoot: dataRoot).list()) ?? []).map { NamedThing(.agent($0.id), $0.name, also: [$0.id] + $0.names.dropFirst()) }
        let files = await panes.openFiles().map { NamedThing(.file($0), ($0 as NSString).lastPathComponent) }
        try? await make.prepareCapture()
        return await MainActor.run {
            let pieces = make.allMetadata.filter { $0.ref != BoardDocument.tableRef && !$0.versions.isEmpty }.map { meta in
                NamedThing(.piece(meta.ref), MakeStudio.name(meta) { make.measure(meta.ref, $0) })
            }
            let items = desk.page.items.filter { !$0.status.isTerminal }.map { NamedThing(.desk($0.handle), $0.plainTitle) }
            return agents + pieces + items + files
        }
    }

    private func standing(ofAgent id: String, name: String, at now: Date) async -> (line: String, waits: Bool) {
        let agent = "peer:" + id, told = Presence.foremostFirst(await Presences.at(dataRoot).known().presences.filter { $0.agent == agent })
        let open = told.filter(\.isOpen)
        if let first = open.first {
            let title = PeerTrust.ownerTrusts(agent, dataRoot: dataRoot) ? first.title.map { " · " + PartFace.oneLine(WorkOverviewRead.safe($0), limit: 80) } : nil
            return (name + " · " + (first.standing == .waiting ? "waiting on you" : first.state) + (first.since.map { " since " + NamedThing.moment($0, at: now) } ?? "") + (title ?? "")
                        + (open.count > 1 ? " · \(open.count - 1) more open" : ""), first.standing == .waiting)
        }
        let reading = await out.out
        if let item = reading.items.first(where: { $0.quote == name }) { return (item.title + " · " + item.stands, item.waits) }
        if let notice = reading.notice { return (name + " · " + notice, false) }
        guard let closed = told.first?.since else { return (name + " · nothing open that I can see", false) }
        return (name + " · not open since " + NamedThing.moment(closed, at: now), false)
    }
}

extension ConversationPanes {
    func openFiles() -> Set<String> {
        Set(held.values.compactMap { pane in
            guard pane.showing.state.live, case .file(let path)? = pane.subject?.thing else { return nil }
            return (path as NSString).expandingTildeInPath
        })
    }
}
