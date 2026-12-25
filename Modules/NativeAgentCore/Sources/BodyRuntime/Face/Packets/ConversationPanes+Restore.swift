import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ConversationPanes+Restore.swift` | Panes that can come back (every one but a deadline's, and one that reads the turn that showed it) come back, each change of the saved list one read, one change and one write, and nothing written when it could not be read (`changeKept`): each one's own ask (the title only when the agent gave one, what it is a view of, face or code, reads and keys as given, whether it stays until closed, whether it is a watch or the user took it out, what the user read or sent back, its glass, what was set in it but a form's values and secrets, and whose hand set each, its showing, when it took its place and the host it is out to, and the place and size the agent last gave its window; never the published face, whose file grants stay off disk) written beside the app's data whenever it is shown or placed (a place or size only as the window accepted it for the showing the pane still has, merged with the remembered one axis by axis), forgotten when it closes or its conversation is archived, one that is a piece in Make named by it and opened from it (else as it was saved, once that piece is gone), each open one shown again through the same show, as the same showing and through one wake however many ask, which answers for that showing alone, one in its conversation when its place comes into sight or a call names it, and one out on the desktop when the HUD comes up, back in its place until then (read under the app's own read authority, with no turn step, published only while its ask is still kept), a taken-out one's window opened quietly, in the order they were taken out, at the depth and place the user last left it (else where the agent asked), a stopped restore keeping every ask, and one that will not show kept closed with its cause (`fault`), named in pane.room and in its place in the conversation, until it is opened again there (`reopen`) or by a show, or let go (`letGo`, a hide) |

extension ConversationPanes {
    struct Kept: Codable, Sendable, Equatable {
        let session: String
        let id: String
        let title: String?
        let face: JSONValue?
        let code: String?
        let reads: JSONValue?
        let keys: JSONValue?
        let glass: GlassLook?
        var addresses: [String]?
        var place: String?
        var x: Double?
        var y: Double?
        var width: Double?
        var height: Double?
        var closed: Date?
        var showing: String?
        var host: ViewHost?
        var since: Date?
        var controls: [String: JSONValue]?
        var hands: [String: String]?
        var fault: String?
        var of: JSONValue?
        var watch: Bool?
        var taken: Bool?
        var heard: Heard?
        var until: String?
        var canShow: Bool { face != nil || code != nil || of != nil }
        var stays: Until { until == "done" ? .done : .closed }
        var piece: String?
        var key: String { PageFaceKey.pane(session, id) }
        var standing: Showing {
            Showing(session: session, pane: id, id: showing ?? "", turn: "", state: .waiting, rowed: showing != nil, since: since ?? .distantPast)
        }
    }

    struct WakeKey: Hashable {
        let pane: String
        let showing: String?
    }

    struct Withdrawn: Error {}

    static let keptFile = "panes.json"
    static let notesKept = 8

    func remember(_ pane: Pane) {
        guard pane.session != Self.shelf else { return }
        changeKept { list in
            let prior = list.first { $0.key == pane.key }
            list.removeAll { $0.key == pane.key }
            if pane.keeps { list.append(Self.kept(pane, prior: prior)) }
        }
    }

    @discardableResult
    func shutKept(where shut: (Kept) -> Bool) -> [Kept] { forgetKept { $0.closed == nil && shut($0) } }

    func waiting(in session: String) -> [Kept] {
        keptPanes().filter { $0.closed == nil && $0.session == session && held[$0.key] == nil }
    }

    var sessionsOpen: Set<String> {
        Set(held.values.filter { $0.ended == nil && $0.session != Self.shelf }.map(\.session) + keptPanes().filter { $0.closed == nil }.map(\.session))
    }

    func comesOut(_ kept: Kept) -> Bool {
        kept.showing == nil || desktop && (kept.host == .desktop || kept.host == .card || kept.watch == true)
    }

    func closedPanes(in session: String) async -> [Kept] {
        let claims = await pages.catalog?.claims
        return keptPanes().filter { $0.closed != nil && $0.session == session && claims?[$0.id] == nil }
            .sorted { ($0.closed ?? .distantPast) > ($1.closed ?? .distantPast) }
    }

    static func placing(_ ask: PaneRoom.Ask, over kept: Kept?) -> PaneRoom.Ask {
        guard let kept else { return ask }
        var merged = ask
        merged.place = ask.place ?? kept.place
        if ask.place == nil { (merged.x, merged.y) = (ask.x ?? kept.x, ask.y ?? kept.y) }
        (merged.width, merged.height) = (ask.width ?? kept.width, ask.height ?? kept.height)
        return merged
    }

    private static func kept(_ pane: Pane, prior: Kept?) -> Kept {
        let (face, code): (JSONValue?, String?) = switch pane.face {
        case .fixed: (whole(pane), nil)
        case .code(let code): (nil, code)
        case .subject: (nil, nil)
        }
        return Kept(session: pane.session, id: pane.id, title: pane.named, face: face, code: code, reads: pane.given, keys: pane.keys,
                    glass: pane.glass, addresses: pane.addresses.isEmpty ? nil : pane.addresses.sorted(), place: prior?.place, x: prior?.x,
                    y: prior?.y, width: prior?.width, height: prior?.height, showing: pane.showing.rowed ? pane.showing.id : nil,
                    host: pane.showing.state.host, since: pane.showing.since, controls: keepable(pane.controls),
                    hands: pane.hands.isEmpty ? nil : pane.hands,
                    of: pane.subject?.given, watch: pane.watch ? true : nil, taken: pane.taken ? true : nil, heard: pane.heard,
                    until: pane.until.said, piece: pane.piece?.ref)
    }

    func placed(_ accepted: PaneRoom.Ask, showing: String) {
        let key = PageFaceKey.pane(accepted.session, accepted.id)
        guard held[key]?.showing.id == showing else { return }
        changeKept { list in
            guard let index = list.firstIndex(where: { $0.closed == nil && $0.key == key }) else { return }
            let merged = Self.placing(accepted, over: list[index])
            (list[index].place, list[index].x, list[index].y) = (merged.place, merged.x, merged.y)
            (list[index].width, list[index].height) = (merged.width, merged.height)
        }
    }

    @discardableResult
    func forgetKept(where gone: (Kept) -> Bool) -> [Kept] {
        changeKept { list in
            let forgotten = list.filter(gone)
            list.removeAll(where: gone)
            return forgotten
        } ?? []
    }

    func restore(frame: @Sendable (PaneRoom.Ask) async -> Void) async {
        for kept in keptPanes() where kept.closed == nil && comesOut(kept) {
            if held[kept.key] == nil { await wake(kept) }
            guard !Task.isCancelled else { return }
        }
        let asks = keptPanes()
        for pane in held.values.sorted(by: { $0.showing.since < $1.showing.since }) where pane.showing.state.host == .desktop || pane.showing.state.host == .card {
            let kept = asks.first { $0.key == pane.key && $0.closed == nil }
            await frame(PaneRoom.Ask(session: pane.session, id: pane.id, turn: nil, close: false, place: kept?.place, x: kept?.x, y: kept?.y,
                                     width: kept?.width, height: kept?.height, quiet: true, host: pane.showing.state.host))
        }
    }

    @discardableResult
    func wake(_ kept: Kept) async -> String? {
        let named = WakeKey(pane: kept.key, showing: kept.showing)
        if let waking = waking[named] { return await waking.value }
        let task = Task { await woken(kept) }
        waking[named] = task
        defer { waking[named] = nil }
        return await task.value
    }

    private func woken(_ kept: Kept) async -> String? {
        let turn = Turn(root: dataRoot, session: kept.session)
        do {
            if let piece = try await self.piece(of: kept) {
                return try await open(piece, session: kept.session, id: kept.id, until: kept.stays, glass: kept.glass.map(Optional.some), turn: turn, door: pageDoor,
                                      waking: kept, checkPresentation: {}).revision
            }
            return try await show(session: kept.session, id: kept.id, title: kept.title, face: kept.face, code: kept.code, reads: kept.reads,
                               keys: kept.keys, of: kept.of, until: kept.stays, glass: kept.glass, turn: turn, door: pageDoor,
                               addresses: Set(kept.addresses ?? []), waking: kept, checkPresentation: {}).revision
        } catch is Withdrawn {
            return nil
        } catch {
            if Task.isCancelled || error is CancellationError || Self.refusal(error).failure.code == "cancelled" { return nil }
            guard keeps(kept) else { return nil }
            let cause = Self.refusal(error).failure.message
            let shut: Void? = changeKept { list in
                for index in list.indices where list[index].closed == nil && list[index].key == kept.key {
                    (list[index].closed, list[index].fault) = (Date(), cause)
                }
            }
            guard shut != nil else { return nil }
            note("The pane " + Self.said(kept) + " did not come back and is kept closed: " + cause)
            tellSettled(kept.session)
            return nil
        }
    }

    func reopen(_ showing: String, in session: String) async {
        guard let faulted = keptPanes().last(where: { $0.session == session && $0.showing == showing && $0.fault != nil }),
              held[faulted.key] == nil else { return }
        changeKept { list in
            for index in list.indices where list[index].fault != nil && list[index].key == faulted.key {
                (list[index].closed, list[index].fault) = (nil, nil)
            }
        }
        if let kept = waiting(in: session).first(where: { $0.showing == showing }) { await wake(kept) }
        tellSettled(session)
    }

    func letGo(_ showing: String, in session: String) {
        guard !forgetKept(where: { $0.session == session && $0.showing == showing && $0.fault != nil }).isEmpty else { return }
        tellSettled(session)
    }

    func keeps(_ kept: Kept) -> Bool {
        held[kept.key] == nil && keptPanes().contains { $0.closed == nil && $0.key == kept.key && $0.showing == kept.showing }
    }

    private var keptURL: URL { dataRoot.appendingPathComponent(Self.keptFile) }

    func keptPanes() -> [Kept] {
        do {
            let saved = try savedPanes()
            if !saved.unread.isEmpty {
                note("\(saved.unread.count) pane(s) kept until closed could not be read and were left out; the others came back.")
            }
            return saved.list
        } catch {
            note("The panes kept until closed could not be read: " + error.localizedDescription)
            return []
        }
    }

    private func savedPanes() throws -> (list: [Kept], unread: [JSONValue]) {
        let data: Data
        do { data = try Data(contentsOf: keptURL) } catch CocoaError.fileReadNoSuchFile { return ([], []) }
        if let list = try? JSONDecoder().decode([Kept].self, from: data) { return (list, []) }
        guard case .array(let rows) = try JSONValue.parse(data) else {
            throw PersistenceCoreError.ioFailure("the kept panes file is not a list")
        }
        var list: [Kept] = [], unread: [JSONValue] = []
        for row in rows {
            if let kept = (try? row.serializedData(pretty: false)).flatMap({ try? JSONDecoder().decode(Kept.self, from: $0) }) { list.append(kept) }
            else { unread.append(row) }
        }
        return (list, unread)
    }

    private struct SavedPanes: Encodable {
        let list: [Kept]
        let unread: [JSONValue]

        func encode(to encoder: Encoder) throws {
            var rows = encoder.unkeyedContainer()
            for pane in list { try rows.encode(pane) }
            for row in unread { try rows.encode(row) }
        }
    }

    @discardableResult
    private func changeKept<Changed>(_ change: (inout [Kept]) -> Changed) -> Changed? {
        let saved: (list: [Kept], unread: [JSONValue])
        do { saved = try savedPanes() } catch {
            note("The panes kept until closed could not be read, so the saved list was left as it is: " + error.localizedDescription)
            return nil
        }
        var list = saved.list
        let changed = change(&list)
        guard list != saved.list else { return changed }
        do {
            if list.isEmpty, saved.unread.isEmpty { try FileManager.default.removeItem(at: keptURL) }
            else {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(SavedPanes(list: list, unread: saved.unread))
                try DurableFiles.atomicWrite(data, to: keptURL, privateFile: true)
            }
        } catch {
            note("The panes kept until closed could not be saved, so they may not come back: " + error.localizedDescription)
        }
        return changed
    }

    func note(_ line: String) {
        guard !restoreNotes.contains(line) else { return }
        restoreNotes = Array((restoreNotes + [line]).suffix(Self.notesKept))
    }
}
