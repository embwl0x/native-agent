import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ConversationPanes+Restore.swift` | Panes kept until closed come back: each one's own ask (the title only when the agent gave one, face or code, reads and keys as given, its glass, and the place and size the agent last gave its window; never the published face, whose file grants stay off disk) written beside the app's data whenever it is shown or placed (a place or size merged with the remembered one axis by axis), kept marked closed when it closes (the newest 12 closed, listed per conversation, never one whose id is now a kept page) and forgotten when its conversation is archived, Keep makes it a page or it settles with its turn, each open one shown again through the same show when the HUD comes up (read under the app's own read authority, with no turn step, published only while its ask is still kept), its window opened quietly behind the others where the user last left it (else where the agent asked), a stopped restore keeping every ask, and one that will not show dropped with one line pane.room reads |

extension ConversationPanes {
    struct Kept: Codable, Sendable {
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
        var key: String { PageFaceKey.pane(session, id) }
    }

    private struct Withdrawn: Error {}

    static let keptFile = "panes.json"
    static let notesKept = 8
    static let closedKept = 12

    func remember(_ pane: Pane) {
        var list = keptPanes()
        let prior = list.first { $0.key == pane.key }
        list.removeAll { $0.key == pane.key }
        if pane.settlesWith == nil { list.append(Self.kept(pane, prior: prior)) }
        writeKept(list)
    }

    func rememberClosed(_ pane: Pane) {
        var list = keptPanes()
        var kept = Self.kept(pane, prior: list.first { $0.key == pane.key })
        kept.closed = Date()
        list.removeAll { $0.key == pane.key }
        writeKept(Self.bounded(list + [kept]))
    }

    @discardableResult
    func shutKept(where shut: (Kept) -> Bool) -> [Kept] {
        var list = keptPanes()
        let now = Date()
        var shutting: [Kept] = []
        for index in list.indices where list[index].closed == nil && shut(list[index]) {
            list[index].closed = now
            shutting.append(list[index])
        }
        if !shutting.isEmpty { writeKept(Self.bounded(list)) }
        return shutting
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
        case .fixed(let face): (face, nil)
        case .code(let code): (nil, code)
        }
        return Kept(session: pane.session, id: pane.id, title: pane.named, face: face, code: code, reads: pane.given, keys: pane.keys,
                    glass: pane.glass, addresses: pane.addresses.isEmpty ? nil : pane.addresses.sorted(), place: prior?.place, x: prior?.x,
                    y: prior?.y, width: prior?.width, height: prior?.height)
    }

    private static func bounded(_ list: [Kept]) -> [Kept] {
        let dropped = Set(list.indices.filter { list[$0].closed != nil }
            .sorted { (list[$0].closed ?? .distantPast) > (list[$1].closed ?? .distantPast) }.dropFirst(closedKept))
        return list.indices.filter { !dropped.contains($0) }.map { list[$0] }
    }

    public func placed(_ ask: PaneRoom.Ask) {
        guard ask.moves, !ask.close else { return }
        var list = keptPanes()
        guard let index = list.firstIndex(where: { $0.closed == nil && $0.key == PageFaceKey.pane(ask.session, ask.id) }) else { return }
        let merged = Self.placing(ask, over: list[index])
        (list[index].place, list[index].x, list[index].y) = (merged.place, merged.x, merged.y)
        (list[index].width, list[index].height) = (merged.width, merged.height)
        writeKept(list)
    }

    @discardableResult
    func forgetKept(where gone: (Kept) -> Bool) -> [Kept] {
        let list = keptPanes()
        let forgotten = list.filter(gone)
        if !forgotten.isEmpty { writeKept(list.filter { !gone($0) }) }
        return forgotten
    }

    public func restore(frame: @Sendable (PaneRoom.Ask) async -> Void) async {
        for kept in keptPanes() where kept.closed == nil {
            if held[kept.key] == nil {
                let turn = Turn(root: dataRoot, session: kept.session)
                let door: Door = { [tools] call in try await tools.pageReply(call, envelope: .native("background:page-read")) }
                let key = kept.key
                let stillKept: PresentationCheck = { [weak self] in
                    guard let self, await self.keeps(key) else { throw Withdrawn() }
                }
                do {
                    _ = try await show(session: kept.session, id: kept.id, title: kept.title, face: kept.face, code: kept.code, reads: kept.reads,
                                       keys: kept.keys, until: .string("closed"), glass: kept.glass, turn: turn, door: door,
                                       addresses: Set(kept.addresses ?? []), checkPresentation: stillKept)
                } catch is Withdrawn {
                    continue
                } catch {
                    if Task.isCancelled || error is CancellationError || Self.refusal(error).failure.code == "cancelled" { return }
                    forgetKept { $0.closed == nil && $0.key == key }
                    note("The pane " + Self.said(kept) + " did not come back and was dropped: "
                        + Self.refusal(error).failure.message)
                    continue
                }
            }
            guard !Task.isCancelled else { return }
            await frame(PaneRoom.Ask(session: kept.session, id: kept.id, turn: nil, close: false, place: kept.place, x: kept.x, y: kept.y,
                                     width: kept.width, height: kept.height, quiet: true))
        }
    }

    private func keeps(_ key: String) -> Bool { keptPanes().contains { $0.closed == nil && $0.key == key } }

    private var keptURL: URL { dataRoot.appendingPathComponent(Self.keptFile) }

    private func keptPanes() -> [Kept] {
        guard FileManager.default.fileExists(atPath: keptURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: keptURL)
            if let list = try? JSONDecoder().decode([Kept].self, from: data) { return list }
            guard case .array(let rows) = try JSONValue.parse(data) else {
                throw PersistenceCoreError.ioFailure("the kept panes file is not a list")
            }
            let kept = rows.compactMap { row in (try? row.serializedData(pretty: false)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }
            if kept.count < rows.count {
                note("\(rows.count - kept.count) pane(s) kept until closed could not be read and were left out; the others came back.")
            }
            return kept
        } catch {
            note("The panes kept until closed could not be read: " + error.localizedDescription)
            return []
        }
    }

    private func writeKept(_ list: [Kept]) {
        var unread: [JSONValue] = []
        if FileManager.default.fileExists(atPath: keptURL.path) {
            guard let data = try? Data(contentsOf: keptURL), case .array(let rows)? = try? JSONValue.parse(data) else {
                note("The panes kept until closed could not be read, so the saved list was left as it is.")
                return
            }
            unread = rows.filter { row in
                (try? row.serializedData(pretty: false)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } == nil
            }
        }
        do {
            if list.isEmpty, unread.isEmpty {
                if FileManager.default.fileExists(atPath: keptURL.path) { try FileManager.default.removeItem(at: keptURL) }
                return
            }
            let rows = try list.map { try JSONValue.parse(JSONEncoder().encode($0)) } + unread
            try DurableFiles.atomicWrite(try JSONValue.array(rows).serializedData(pretty: false), to: keptURL, privateFile: true)
        } catch {
            note("The panes kept until closed could not be saved, so they may not come back: " + error.localizedDescription)
        }
    }

    private func note(_ line: String) {
        restoreNotes = Array((restoreNotes + [line]).suffix(Self.notesKept))
    }
}
