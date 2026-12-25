import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Drawing.swift` | What a conversation keeps of each view shown in it: that showing's still (`PartFace.stilled`, a secret-named control or field masked by its name and every word masked as a face's input is) in one file beside its transcript (`chat/views/<conversation>/<showing>.json`, archived and cleared with it), known by its conversation and showing; the first is on disk before the view is shown (`saved` says why not), then it is written behind the view as it changes, one write at a time and the newest only, a write that failed staying owed until one lands, held back while its conversation is archived; the last, marked ended when the showing is over, tells it (`ViewSettled`) once it is written; read back off the main actor only for the conversation, showing and pane its row names, never past the size limit, with no source open; what of its open views' drawings has changed or gone to another place is one cheap value (`revisions`); a view that could not come back says why in its place, on its last still or, with none, on its title; and one come into sight (`sight`), a waiting showing woken, one that could not come back opened again or let go when the place asks, else its sources opened afresh: a file through the attachments' fence and only at the version drawn, a web picture by its address, a Make piece at its version, a movie or live page named, not played |

public struct ViewSettled: NotificationCenter.AsyncMessage {
    public typealias Subject = NSObject
    public let root: String
    public let session: String
}

extension ConversationPanes {
    static let stillsHeld = 64

    private struct Unsaved: LocalizedError {
        let words: String
        var errorDescription: String? { words }
    }

    struct StillKey: Hashable, Sendable {
        let session: String
        let showing: String
    }

    struct Owed: Sendable {
        let drawing: ViewDrawing
        var fault: String?
        var due = true
    }

    func draw(_ pane: Pane) {
        guard pane.showing.rowed, let face = pane.published else { return }
        let key = pane.showing.still
        owed[key] = Owed(drawing: ViewDrawing(session: pane.session, view: pane.view, at: Date(), ended: pane.ended, face: face, glass: pane.glass),
                         fault: owed[key]?.fault)
        for (key, late) in owed where late.fault != nil { owed[key]?.due = true }
        save()
    }

    @discardableResult
    func drawLast(_ pane: Pane) -> Pane {
        guard pane.ended == nil else { return pane }
        var last = pane
        last.ended = Date()
        draw(last)
        return last
    }

    private func save() {
        guard saving == nil, owed.contains(where: { $0.value.due && !archiving.contains($0.key.session) }) else { return }
        saving = Task { await saveStills() }
    }

    private func saveStills() async {
        while let (key, next) = owed.first(where: { $0.value.due && !archiving.contains($0.key.session) }) {
            owed[key]?.due = false
            do {
                let prior = stills[key]
                let still = try await Self.masked(next.drawing, after: prior)
                guard owed[key] != nil else { continue }
                hold(still, as: key)
                if next.fault != nil || still != prior {
                    guard let file = stillFile(key) else { throw Unsaved(words: "its conversation has no folder") }
                    try await Self.write(still, to: file)
                }
                if owed[key]?.due == true { owed[key]?.fault = nil } else { owed[key] = nil }
                if still.ended != nil { tellSettled(key.session) }
            } catch {
                owed[key]?.fault = error.localizedDescription
                note("The conversation could not keep the view \u{201C}" + next.drawing.view.title + "\u{201D} as it last was: " + error.localizedDescription)
            }
        }
        saving = nil
    }

    @concurrent private static func masked(_ drawing: ViewDrawing, after prior: ViewDrawing?) async throws -> ViewDrawing {
        let face = try JSONValue.fromEncodable(Self.still(drawing.face)).mapStrings(NativeAgentSecretRedactor.maskFaceText)
        var still = drawing
        still.face = try JSONDecoder().decode(PartFace.self, from: face.serializedData(pretty: false))
        if let prior, prior.face == still.face, prior.view == still.view { still.at = prior.at }
        return still
    }

    @concurrent private static func write(_ still: ViewDrawing, to file: URL) async throws {
        let data = try JSONEncoder().encode(still)
        guard data.count <= ViewDrawing.byteLimit else { throw Unsaved(words: "it is larger than a conversation keeps") }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try DurableFiles.atomicWrite(data, to: file, privateFile: true)
    }

    func stillsSaved() async {
        while let saving { await saving.value }
    }

    func saved(_ showing: Showing) async -> String? {
        await stillsSaved()
        guard let late = owed[showing.still] else { return stills[showing.still] == nil ? "it did not draw" : nil }
        return late.fault ?? "its conversation is being archived"
    }

    public func archives(_ session: String) async {
        await stillsSaved()
        archiving.insert(session)
    }

    public func stays(_ session: String) {
        archiving.remove(session)
        save()
    }

    func tellSettled(_ session: String) {
        NotificationCenter.default.post(ViewSettled(root: dataRoot.standardizedFileURL.path, session: session))
    }

    func forgetStills(where gone: (StillKey) -> Bool) async {
        owed = owed.filter { !gone($0.key) }
        await stillsSaved()
        stills = stills.filter { !gone($0.key) }
    }

    func deleteStill(_ showing: Showing) async {
        await forgetStills { $0 == showing.still }
        if let file = stillFile(showing.still) { delete(file) }
    }

    func deleteStills(session: String) async {
        await forgetStills { $0.session == session }
        if let folder = DataRootPaths.chatViews(of: session, in: dataRoot) { delete(folder) }
    }

    private func delete(_ url: URL) {
        do { try FileManager.default.removeItem(at: url) }
        catch CocoaError.fileNoSuchFile { return }
        catch { note("What a conversation kept of its views could not be deleted: " + error.localizedDescription) }
    }

    public struct Revision: Equatable, Sendable {
        public let showing: String
        public let at: Date?
        public let live: Bool
        public let host: ViewHost?
    }

    public func revisions(session: String) -> [Revision] {
        panes(in: session).map {
            Revision(showing: $0.showing.id, at: stills[$0.showing.still]?.at, live: $0.ended == nil, host: $0.showing.state.host)
        }
    }

    public func drawings(session: String, views: [ShownView]) async -> [String: ViewDrawing] {
        guard !views.isEmpty else { return [:] }
        let read = await stillsRead(views, in: session)
        var open = Set(panes(in: session).filter { $0.ended == nil }.map(\.showing.id))
        var faulted: [String: Kept] = [:]
        for kept in keptPanes() where kept.session == session {
            guard let showing = kept.showing else { continue }
            if kept.closed == nil, held[kept.key] == nil { open.insert(showing) }
            if kept.fault != nil { faulted[showing] = kept }
        }
        var found: [String: ViewDrawing] = [:]
        for view in views {
            let kept = faulted[view.showing].flatMap { $0.id == view.pane ? $0 : nil }
            guard var drawing = stills[StillKey(session: session, showing: view.showing)] ?? read[view.showing]
                    ?? kept.map({ ViewDrawing(session: session, view: view, at: $0.closed ?? Date(), face: PartFace(title: view.title, sections: [])) }),
                  drawing.names(view, in: session) else { continue }
            drawing.ended = open.contains(view.showing) ? nil : drawing.ended ?? kept?.closed ?? drawing.at
            drawing.fault = kept?.fault
            found[view.showing] = drawing
        }
        return found
    }

    public func sight(session: String, view: ShownView, ask: ViewAsk) async -> ViewDrawing? {
        switch ask {
        case .sight: break
        case .open: await reopen(view.showing, in: session)
        case .letGo: letGo(view.showing, in: session)
        case .read(let line):
            await heard(view, in: session, line: line)
            return nil
        case .sentBack(let line, let tone):
            await heard(view, in: session, line: line, sentBack: tone)
            return nil
        }
        if let kept = waiting(in: session).first(where: { $0.showing == view.showing && $0.id == view.pane }) { await wake(kept) }
        guard var drawing = await drawings(session: session, views: [view])[view.showing] else { return nil }
        var again: [String: PartFace.Seen] = [:]
        for (src, seen) in drawing.face.drawnSources { again[src] = await reopened(src, seen) }
        drawing.face = drawing.face.seeing(again, page: drawing.page, liveElsewhere: 0)
        return drawing
    }

    private func hold(_ drawing: ViewDrawing, as key: StillKey) {
        if stills.count >= Self.stillsHeld {
            let open = Set(held.values.map(\.showing.still))
            stills = stills.filter { open.contains($0.key) || owed[$0.key] != nil }
        }
        stills[key] = drawing
    }

    private func stillsRead(_ views: [ShownView], in session: String) async -> [String: ViewDrawing] {
        let files = views.compactMap { view -> (view: ShownView, key: StillKey, file: URL)? in
            let key = StillKey(session: session, showing: view.showing)
            guard stills[key] == nil, let file = stillFile(key) else { return nil }
            return (view, key, file)
        }
        guard !files.isEmpty else { return [:] }
        let (read, faults) = await Self.stills(files.map { ($0.view, $0.file) }, in: session)
        for fault in faults { note("A view's saved still could not be read: " + fault) }
        for (view, key, file) in files {
            if let drawing = read[view.showing], stills[key] == nil, FileManager.default.fileExists(atPath: file.path) { hold(drawing, as: key) }
        }
        return read
    }

    @concurrent private static func stills(_ files: [(view: ShownView, file: URL)], in session: String) async
        -> (read: [String: ViewDrawing], faults: [String]) {
        var read: [String: ViewDrawing] = [:], faults: [String] = []
        for (view, file) in files {
            do {
                guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= ViewDrawing.byteLimit else { continue }
                var drawing = try JSONDecoder().decode(ViewDrawing.self, from: Data(contentsOf: file))
                guard drawing.names(view, in: session) else { continue }
                drawing.face = drawing.face.stilled().sourced()
                read[view.showing] = drawing
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch { faults.append(error.localizedDescription) }
        }
        return (read, faults)
    }

    private func stillFile(_ key: StillKey) -> URL? {
        guard let folder = DataRootPaths.chatViews(of: key.session, in: dataRoot), UUID(uuidString: key.showing) != nil else { return nil }
        return folder.appendingPathComponent(key.showing + ".json")
    }

    private func reopened(_ src: String, _ seen: PartFace.Seen) async -> PartFace.Seen {
        guard seen.refused == nil else { return seen }
        var again = seen
        switch PartFace.Viewport.origin(src) {
        case .success(.file(let path)):
            guard case .success(let file) = await SecurityCenter.fencedAttachment(path, dataRoot: dataRoot, turn: nil) else {
                again.refused = "the file is no longer here to show"
                return again
            }
            guard let version = seen.version, Self.stamp(file) == version else {
                again.refused = "the file has changed since this was drawn"
                return again
            }
            again.grant = Self.grant(file)
        case .success(.piece(let ref, _)):
            let studio = MakeStudio(dataRoot: dataRoot)
            guard let version = seen.version.flatMap({ Int($0) }).flatMap({ (try? studio.readMeta(ref))?.made($0) }) else {
                again.refused = "Make no longer holds the version this showed"
                return again
            }
            let file = studio.url(ref, version)
            if MakeStudio.imageTypes.contains(MakeStudio.fileType(file)) { again.grant = Self.grant(file) }
        case .success(.remote(let url)): again.url = url.absoluteString
        case .failure: break
        }
        return again
    }

    static func stamp(_ file: URL) -> String? {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            .map { String(Int64($0.timeIntervalSince1970 * 1000)) }
    }

    private static func grant(_ file: URL) -> ResourceGrant? {
        (try? file.bookmarkData()).map { ResourceGrant(id: UUID(), name: file.lastPathComponent, bookmark: $0, writable: false) }
    }
}
