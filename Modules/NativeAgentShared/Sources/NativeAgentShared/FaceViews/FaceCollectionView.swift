import Foundation
import Observation
import SwiftUI
import Accessibility
// Blueprint: | `FaceCollectionView.swift` | Revision-bound collection and item demands, restoration and selection once a complete list establishes absence |

@MainActor @Observable public final class FaceCollectionReads {
    struct Collection {
        let latest = LatestRead()
        var source: PartFace.Section
        var section: PartFace.Section
        var request: FaceReadRequest?
        var failure: String?
        var cancelled = false
        var task: Task<Void, Never>?
        var rowScopes: [String: String] = [:]
        var leases: [(request: FaceReadRequest, door: any FaceDoor)] = []
    }
    struct Reading {
        let face: PartFace
        let request: FaceReadRequest
        let door: any FaceDoor
        @MainActor var scoped: any FaceDoor { door.scoped(to: request.scope) }
    }
    struct Item {
        let identity: FaceReadRequest
        let request: FaceReadRequest
        let door: any FaceDoor
        var reading: Reading?
        var failure: String?
        var cancelled = false
        var task: Task<Void, Never>?
    }
    private(set) var collections: [String: Collection] = [:]
    private(set) var items: [String: Item] = [:]
    private var holders: [UUID: Set<String>] = [:]
    public init() {}

    public func read(_ item: String) -> PartFace? { items[item]?.reading?.face }

    func section(_ source: PartFace.Section) -> PartFace.Section {
        guard let held = collections[source.id], held.source == source else { return source }
        return held.section
    }

    func scope(section: PartFace.Section, row: String) -> String? {
        guard let collection = collections[section.id], collection.source == section else { return nil }
        return collection.rowScopes[row]
    }

    func hold(_ sources: [PartFace.Section], items demands: [FaceReadRequest], by viewer: UUID, door: any FaceDoor,
              anchor: FaceItemID? = nil) {
        holders[viewer] = Set(demands.map(\.key) + sources.map(\.id))
        for source in sources {
            if let held = collections[source.id], held.source == source { continue }
            guard var held = collections[source.id] else {
                collections[source.id] = Collection(source: source, section: source)
                if let anchor, anchor.section == source.id, let more = source.more, !source.containsRow(where: { $0.id == anchor.row }) {
                    load(source, cursor: more.next, anchor: anchor.row, door: door, starting: source)
                }
                continue
            }
            if let revision = source.collectionRevision, held.section.collectionRevision == revision {
                let firstIDs = Set(source.rows.map(\.id))
                var section = source
                if !held.rowScopes.isEmpty {
                    section.rows += held.section.rows.filter { held.rowScopes[$0.id] != nil && !firstIDs.contains($0.id) }
                    section.more = held.section.more
                    section.footer = held.section.footer
                }
                for row in source.allRows { held.rowScopes.removeValue(forKey: row.id) }
                held.source = source
                held.section = section
                held.latest.write { collections[source.id] = held }
            } else if held.leases.isEmpty || source.more == nil {
                release(held)
                collections[source.id] = Collection(source: source, section: source)
            } else {
                held.task?.cancel()
                held.source = source
                held.latest.write { collections[source.id] = held }
                load(source, cursor: source.more?.next, anchor: anchor?.section == source.id ? anchor?.row : nil, door: door,
                     minimumRows: held.section.rows.count, starting: source)
            }
        }
        for identity in demands {
            if items[identity.key]?.identity == identity { continue }
            let previous = items[identity.key]
            let kept = previous?.identity.expectedCall == identity.expectedCall ? previous?.reading : nil
            if let previous { release(previous, keeping: kept) }
            var reader = door
            for source in sources {
                guard let scope = scope(section: source, row: identity.key), section(source).containsRow(where: { $0.id == identity.key }) else { continue }
                reader = door.scoped(to: scope)
                break
            }
            read(identity, door: reader, keeping: kept)
        }
        releaseUnheld()
    }

    private func read(_ identity: FaceReadRequest, door reader: any FaceDoor, keeping kept: Reading? = nil) {
        let request = FaceReadRequest(id: UUID(), key: identity.key, expectedCall: identity.expectedCall, revision: identity.revision,
                                      cursor: identity.cursor, anchor: identity.anchor, query: identity.query)
        items[request.key] = Item(identity: identity, request: request, door: reader, reading: kept)
        let task = Task {
            do {
                let face = try await reader.readFace(request)
                try Task.checkCancellation()
                guard items[request.key]?.request == request else { return }
                items[request.key]?.reading = Reading(face: face, request: request, door: reader)
                if let kept { await kept.door.releaseFace(kept.request) }
            } catch {
                guard items[request.key]?.request == request else { return }
                if error is CancellationError || Task.isCancelled { items[request.key]?.cancelled = true }
                else { items[request.key]?.failure = error.localizedDescription }
                items[request.key]?.reading = nil
                if let kept { await kept.door.releaseFace(kept.request) }
            }
            if items[request.key]?.request == request { items[request.key]?.task = nil }
        }
        items[request.key]?.task = task
    }

    func again(_ key: String) {
        guard let item = items[key], item.task == nil else { return }
        release(item)
        read(item.identity, door: item.door)
    }

    func release(_ viewer: UUID) { holders.removeValue(forKey: viewer); releaseUnheld() }

    private func releaseUnheld() {
        let held = holders.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for key in Array(items.keys) where !held.contains(key) {
            if let item = items.removeValue(forKey: key) { release(item) }
        }
        for key in Array(collections.keys) where !held.contains(key) {
            if let collection = collections.removeValue(forKey: key) { release(collection) }
        }
    }

    private func release(_ collection: Collection) {
        collection.task?.cancel()
        Task {
            await collection.task?.value
            for lease in collection.leases { await lease.door.releaseFace(lease.request) }
        }
    }

    private func release(_ item: Item, keeping kept: Reading? = nil) {
        item.task?.cancel()
        Task {
            await item.task?.value
            if kept?.request != item.request { await item.door.releaseFace(item.request) }
            if let shown = item.reading, shown.request != item.request, shown.request != kept?.request { await shown.door.releaseFace(shown.request) }
        }
    }

    func more(_ source: PartFace.Section, anchor: String?, door: any FaceDoor) {
        let current = section(source)
        guard let more = current.more else { return }
        if let held = collections[source.id], held.source != source || held.task != nil { return }
        if collections[source.id] == nil { collections[source.id] = Collection(source: source, section: source) }
        load(source, cursor: more.next, anchor: anchor, door: door)
    }

    func follow(_ source: PartFace.Section, door: any FaceDoor) {
        if let held = collections[source.id], held.failure != nil || held.cancelled { return }
        more(source, anchor: nil, door: door)
    }

    private func load(_ source: PartFace.Section, cursor: String?, anchor: String?, door: any FaceDoor,
                      minimumRows: Int? = nil, starting: PartFace.Section? = nil) {
        guard let previous = collections[source.id] else { return }
        let current = starting ?? section(source)
        let request = FaceReadRequest(id: UUID(), key: source.id, expectedCall: source.more?.read ?? current.more?.read,
                                      revision: cursor == nil ? nil : current.collectionRevision,
                                      cursor: cursor, anchor: anchor)
        if cursor != nil, request.revision == nil {
            collections[source.id]?.failure = "The collection needs one consistent revision to read more."
            return
        }
        collections[source.id]?.request = request
        collections[source.id]?.failure = nil
        collections[source.id]?.cancelled = false
        let task = Task {
            guard collections[source.id]?.request == request else { return }
            defer {
                if collections[source.id]?.request == request { collections[source.id]?.task = nil }
            }
            guard collections[source.id]?.source == source else { return }
            var toRelease: [(request: FaceReadRequest, door: any FaceDoor)] = []
            do {
                _ = try await previous.latest.read({ () async throws -> (PartFace.Section, [String: String], Bool, String?) in
                    var face: PartFace
                    var completed = request
                    var replacing = starting != nil
                    toRelease.append((request, door))
                    do { face = try await door.readFace(request) }
                    catch let error as PartCallError where error.code == "collection_changed" && request.cursor != nil {
                        try Task.checkCancellation()
                        guard collections[source.id]?.request == request, collections[source.id]?.source == source else {
                            throw CancellationError()
                        }
                        replacing = true
                        completed = .init(id: UUID(), key: source.id, expectedCall: request.expectedCall,
                                          query: request.query)
                        toRelease.append((completed, door))
                        face = try await door.readFace(completed)
                    }
                    var accumulated = completed.cursor == nil ? nil : starting
                    var cursors = replacing ? Set<String>() : Set(previous.leases.compactMap { $0.request.cursor })
                    var scopes: [String: String] = [:]
                    let restoring = minimumRows ?? (completed.cursor == nil && request.cursor != nil ? current.rows.count : 0)
                    while true {
                        try Task.checkCancellation()
                        guard collections[source.id]?.request == request else { throw CancellationError() }
                        guard var next = face.sections.first(where: { $0.id == source.id }) else {
                            throw PartCallError(code: "collection_unconfirmed", message: "The collection owner did not return section " + source.id + ".")
                        }
                        var added = next.rows
                        if let previous = accumulated ?? (completed.cursor != nil ? current : nil) {
                            guard let revision = next.collectionRevision, revision == previous.collectionRevision else {
                                throw PartCallError(code: "collection_changed", message: "The collection changed while restoring this reading.")
                            }
                            next.revision = revision
                            if let cursor = completed.cursor { cursors.insert(cursor) }
                            if let more = next.more, cursors.contains(more.next) {
                                throw PartCallError(code: "collection_unconfirmed", message: "The collection owner did not advance its continuation.")
                            }
                            let ids = Set(previous.rows.map(\.id))
                            added = next.rows.filter { !ids.contains($0.id) }
                            next.rows = previous.rows + added
                            if added.isEmpty, next.more != nil {
                                throw PartCallError(code: "collection_unconfirmed", message: "The continuation supplied no new rows.")
                            }
                            if accumulated == nil { scopes = collections[source.id]?.rowScopes ?? [:] }
                        }
                        let scope = completed.scope
                        for row in added {
                            for descendant in row.descendants { scopes[descendant.id] = scope }
                        }
                        accumulated = next
                        let needsAnchor = replacing && anchor.map { id in !next.containsRow { $0.id == id } } == true
                        guard next.rows.count < restoring || needsAnchor, let more = next.more else {
                            return (next, scopes, replacing, nil)
                        }
                        guard let revision = next.collectionRevision else {
                            throw PartCallError(code: "collection_unconfirmed", message: "The collection owner did not advance its continuation.")
                        }
                        completed = .init(id: UUID(), key: source.id, expectedCall: more.read, revision: revision,
                                          cursor: more.next, anchor: anchor)
                        toRelease.append((completed, door))
                        do { face = try await door.readFace(completed) }
                        catch where !(error is CancellationError) && !Task.isCancelled && (error as? PartCallError)?.code != "collection_changed" {
                            return (next, scopes, replacing, error.localizedDescription)
                        }
                    }
                }, publish: { next, scopes, replacing, issue in
                    guard var held = collections[source.id], held.request == request, held.source == source else { return }
                    let visibleScopes = Set(scopes.values)
                    let retained = toRelease.filter { visibleScopes.contains($0.request.scope) }
                    toRelease.removeAll { visibleScopes.contains($0.request.scope) }
                    if replacing {
                        toRelease.append(contentsOf: held.leases)
                        held.leases = retained
                    } else { held.leases.append(contentsOf: retained) }
                    held.rowScopes = scopes
                    held.section = next
                    held.failure = issue
                    collections[source.id] = held
                })
            } catch {
                if collections[source.id]?.request == request, collections[source.id]?.source == source {
                    if error is CancellationError || Task.isCancelled { collections[source.id]?.cancelled = true }
                    else { collections[source.id]?.failure = error.localizedDescription }
                    if let starting, var held = collections[source.id] {
                        toRelease.append(contentsOf: held.leases)
                        (held.section, held.rowScopes, held.leases) = (starting, [:], [])
                        collections[source.id] = held
                    }
                }
            }
            if !toRelease.isEmpty {
                Task { [toRelease] in
                    for lease in toRelease { await lease.door.releaseFace(lease.request) }
                }
            }
        }
        collections[source.id]?.task = task
    }

    func cancel(_ key: String) {
        if items[key]?.task != nil { items[key]?.cancelled = true }
        items[key]?.task?.cancel()
        if collections[key]?.task != nil { collections[key]?.cancelled = true }
        collections[key]?.task?.cancel()
    }
}

public struct FaceItemView: View {
    private let item: String
    private let readCall: PartFace.Call?
    private let revision: String?
    private let reader: any FaceDoor
    private let session: FacePageSession
    private let leaf: ((PartFace.Block) -> AnyView)?
    private let observation: UUID?
    private let onRead: ((String?) -> Void)?
    private let query: String?
    private let filters: Bool
    private let frame: FacePageFrame?
    private let shows: ((PartFace) -> PartFace)?
    @State private var viewer = UUID()
    @Environment(\.faceHoldsDocuments) private var holdsDemands
    @Environment(\.faceStyle) private var style
    public init(item: String, readCall: PartFace.Call? = nil, revision: String? = nil, query: String? = nil, door: any FaceDoor,
                reader: (any FaceDoor)? = nil, session: FacePageSession, leaf: ((PartFace.Block) -> AnyView)? = nil,
                shows: ((PartFace) -> PartFace)? = nil, filters: Bool = true, observation: UUID? = nil, frame: FacePageFrame? = nil,
                onRead: ((String?) -> Void)? = nil) {
        self.item = item; self.readCall = readCall; self.revision = revision; self.reader = reader ?? door
        self.session = session; self.leaf = leaf; self.query = query; self.filters = filters
        self.observation = observation; self.onRead = onRead; self.frame = frame; self.shows = shows
    }
    private var request: FaceReadRequest { .init(id: viewer, key: item, expectedCall: readCall, revision: revision, query: query) }
    public var body: some View {
        Group {
            if let held = session.collections.items[item] {
                if let reading = held.reading {
                    FaceView(face: shows?(reading.face) ?? reading.face, door: reading.scoped, session: session, leaf: leaf, filters: filters, frame: frame)
                        .environment(\.faceLights, reading.request.query.map(FaceFound.lights) ?? "")
                        .environment(\.faceRowsPage, nil)
                }
                else if let failure = held.failure { Text(failure).foregroundStyle(style.inks.bad).textSelection(.enabled) }
                else if held.cancelled { Text("Stopped waiting for this item.").foregroundStyle(.secondary) }
                else { FaceWaitingLine(words: "Waiting on " + reader.waitingOn + "…", cancel: { session.collections.cancel(item) }) }
            } else { FaceWaitingLine(words: "Waiting on " + reader.waitingOn + "…") }
        }
        .onAppear { hold() }
        .onChange(of: request) { _, _ in hold() }
        .onChange(of: holdsDemands) { _, _ in hold() }
        .onChange(of: completedRead, initial: true) { _, _ in reportRead() }
        .onChange(of: observation) { _, _ in reportRead() }
        .onDisappear { session.collections.release(viewer) }
    }
    private func hold() { session.collections.hold([], items: holdsDemands ? [request] : [], by: viewer, door: reader) }
    private var completedRead: UUID? {
        guard holdsDemands, let held = session.collections.items[item], held.identity == request,
              held.reading?.request == held.request || held.failure != nil || held.cancelled else { return nil }
        return held.request.id
    }
    private func reportRead() {
        guard completedRead != nil, let held = session.collections.items[item] else { return }
        onRead?(held.reading?.request == held.request ? nil : held.failure ?? "The mounted item read was cancelled.")
    }
}

public struct FaceSelectionView: View {
    private let face: PartFace
    private let page: String
    private let session: FacePageSession
    @Binding private var selection: String?
    private let door: any FaceDoor
    private let listing: (any FaceDoor) -> FaceView
    private let detail: (String, PartFace.Row?) -> AnyView
    private let selectionRows: [PartFace.Row]?
    private let cover: (() -> AnyView)?
    private let covered: Bool
    @State private var retainedSelection: PartFace.Row?
    @State private var previousOrder: [String] = []
    private struct Listing: Equatable {
        let ids: [String]
        let complete: Bool
    }
    public init(snapshot: PartFaceSnapshot? = nil, drawn: PartFace?, title: String, header: Bool = false, session: FacePageSession,
                selection: Binding<String?>? = nil, door: any FaceDoor, page: String, leaf: ((PartFace.Block) -> AnyView)? = nil,
                selectionRows: [PartFace.Row]? = nil, rowFilter: ((PartFace.Row) -> Bool)? = nil, filters: Bool = true,
                cover: (() -> AnyView)? = nil, covered: Bool = false, frame: FacePageFrame,
                detail: @escaping (String, PartFace.Row?) -> AnyView) {
        face = drawn ?? PartFace(sections: [])
        self.session = session; self.door = door; self.detail = detail; self.page = page; self.selectionRows = selectionRows; self.cover = cover; self.covered = covered
        _selection = selection ?? Binding(get: { session.open }, set: { session.open = $0 })
        listing = { FaceView(snapshot: snapshot, drawn: drawn, title: title, header: header, door: $0, session: session, leaf: leaf,
                             rowFilter: rowFilter, filters: filters, frame: frame) }
    }
    private var collection: PartFace.Section? {
        face.sections.first(where: { $0.id == face.detail?.of }).map { session.collections.section($0) }
    }
    private var rows: [PartFace.Row] { selectionRows ?? collection?.rows ?? [] }
    private var complete: Bool { selectionRows != nil || (collection != nil && collection?.more == nil) }
    private var selectedRow: PartFace.Row? {
        if let row = rows.first(where: { $0.id == selection }) { return row }
        if !complete, retainedSelection?.id == selection { return retainedSelection }
        return nil
    }
    private var selectingDoor: ClosureFaceDoor {
        ClosureFaceDoor(open: { link in
            if case .page(let target, item: _?)? = FaceLink(link), target == page,
               let row = rows.first(where: { $0.open == link }) { selection = row.id }
            else { door.open(link) }
        }, read: { try await door.read($0) }, pageRead: { try await door.readFace($0) },
                        releaseFace: { await door.releaseFace($0) }, scope: { door.scoped(to: $0) }, hand: door.hand, perform: { await door.act($0) })
    }
    public var body: some View {
        FaceBeside(open: selection, takesFocus: { session.takeTouched() != nil }, close: {
            selection = nil
            session.recall()
        }) {
            ZStack(alignment: .topLeading) {
                listing(selectingDoor)
                    .opacity(covered ? 0 : 1).disabled(covered).accessibilityHidden(covered)
                if let cover {
                    cover()
                        .opacity(covered ? 1 : 0).allowsHitTesting(covered).accessibilityHidden(!covered)
                }
            }
        } reading: {
            if let selection { detail(selection, selectedRow).id(selection) }
        }
        .onAppear { retainedSelection = selectedRow }
        .onChange(of: selection) { _, _ in
            retainedSelection = selectedRow
            previousOrder = []
        }
        .onChange(of: Listing(ids: rows.map(\.id), complete: complete)) { old, new in
            guard let selection else { return }
            if new.ids.contains(selection) {
                retainedSelection = selectedRow
                previousOrder = []
                return
            }
            let order = old.ids.contains(selection) ? old.ids : previousOrder
            guard new.complete else { previousOrder = order; return }
            guard let index = order.firstIndex(of: selection) else { return }
            let survivors = Set(new.ids)
            self.selection = order.dropFirst(index + 1).first { survivors.contains($0) } ?? new.ids.first
            AccessibilityNotification.Announcement(rows.first { $0.id == self.selection }?.title ?? "No items in this collection.").post()
        }
    }
}
