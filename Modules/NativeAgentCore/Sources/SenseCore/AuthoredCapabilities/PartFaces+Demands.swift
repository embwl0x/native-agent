import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFaces+Demands.swift` | Held item and body demands, request-scoped reads and document projection, and whether the app itself decides what a page's rows do (`decides`) |

extension PartFaces {
    public typealias DemandRead = @Sendable (PartFace.Call) async throws -> JSONValue
    public typealias Body = @MainActor @Sendable (_ item: String) async throws -> (text: String, revision: String?)
    public typealias Item = @Sendable (_ item: String, _ request: FaceReadRequest) async throws -> PartFace
    package typealias SourcedItem = @Sendable (_ item: String, _ request: FaceReadRequest) async throws
        -> (face: PartFace, sources: [String: [String]])
    struct ItemDemand: Sendable {
        let page: String
        let item: String
        let request: FaceReadRequest
        let snapshot: PartFaceSnapshot
    }

    public func reads(_ read: @escaping DemandRead, project: @escaping Call) {
        demandRead = read; documentProjection = project
    }

    public func register(page id: String, contains: (@Sendable (String) async throws -> Bool)? = nil, body: @escaping Body) {
        bodies[id] = body
        bodyClaims[id] = contains
    }

    public func register(page id: String, contains: (@Sendable (String) async throws -> Bool)? = nil, item: @escaping Item) {
        register(page: id, contains: contains, readingItem: { key, request in (try await item(key, request), [:]) })
    }

    package func register(page id: String, contains: (@Sendable (String) async throws -> Bool)? = nil,
                          readingItem: @escaping SourcedItem) {
        items[id] = readingItem
        itemClaims[id] = contains
    }

    public func hasItem(page id: String, item: String) async throws -> Bool {
        let root = rootPage(id)
        if items[root] != nil {
            if let contains = itemClaims[root] { return try await contains(item) }
            return true
        }
        _ = await standing(page: root)
        guard let source = currentSource(id) else {
            if let error = currentSnapshot(id)?.error { throw error }
            if packets[root] != nil {
                throw PartCallError(code: "page_unread", message: "Read the \(id) page before opening an item.")
            }
            return false
        }
        if source.native { return false }
        return try PartFace.Keys(packet: source.input).rows[item]?.read != nil
    }

    public func decides(page id: String) -> Bool {
        let root = rootPage(id)
        return stemPages.contains(root) || items[root] != nil
    }

    public func shownItem(page id: String, named words: String) async -> (id: String, open: String?)? {
        _ = await standing(page: rootPage(id))
        let snapshot = currentSnapshot(id)
        let sections = (snapshot?.drawnFace?.sections ?? []) + (snapshot?.levers ?? [])
        let rows = sections.flatMap(\.allRows)
        func normalized(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
        let wanted = normalized(words)
        func same(_ shown: String?) -> Bool { shown.map(normalized) == wanted }
        if let row = rows.first(where: { same($0.id) }) { return (row.id, row.open) }
        if let section = sections.first(where: { same($0.id) }) { return (section.id, nil) }
        let matches = rows.filter { same($0.title) }.map { ($0.id, $0.open) }
            + sections.filter { same($0.title) }.map { ($0.id, nil as String?) }
        guard let target = matches.first, matches.allSatisfy({ $0 == target }) else { return nil }
        return target
    }

    public func shownText(page id: String, item: String, rows: Bool, includeAccountBalance: Bool = false,
                          reading: (@Sendable ([String]) -> Void)? = nil) async -> String? {
        _ = await standing(page: rootPage(id))
        let snapshot = currentSnapshot(id)
        let sections = (snapshot?.drawnFace?.sections ?? []) + (snapshot?.levers ?? [])
        var shown: PartFace.Section
        if let section = sections.first(where: { $0.id == item && $0.block == nil }) {
            shown = section
        } else if rows, let section = sections.first(where: { $0.allRows.contains { $0.id == item } }),
                  let row = section.allRows.first(where: { $0.id == item }) {
            shown = section
            shown.rows = [row]
            shown.more = nil
        } else { return nil }
        shown.folded = nil
        if let snapshot { reading?(snapshot.sources(in: [shown])) }
        return PartFace(sections: [shown]).text(door: true, page: id, includeAccountBalance: includeAccountBalance)
    }

    public func releaseItem(page id: String, item: String, request: UUID) {
        let namespace = id + "/" + item
        guard let read = reads[namespace], read.itemRequest == request else { return }
        read.gate.write {
            reads.removeValue(forKey: namespace)
            itemDemands.removeValue(forKey: namespace)
        }
        inverses = inverses.filter { $0.key.page != namespace }
    }

    public func heldPresentation(page id: String, request: FaceReadRequest) throws -> PartFace {
        guard let demand = itemDemands[id + "/" + request.scope], demand.request == request, let face = demand.snapshot.face else {
            throw PartCallError(code: "page_read_released", message: "This page demand is no longer held. Open it again to read it.")
        }
        return face
    }

    func currentSnapshot(_ id: String) -> PartFaceSnapshot? { itemDemands[id]?.snapshot ?? snapshots[id] }

    func rootPage(_ id: String) -> String {
        guard let parent = itemDemands[id]?.page else { return id }
        return rootPage(parent)
    }
    func currentSource(_ id: String) -> Source? { sources[rootPage(id)] }

    public func readItem(page id: String, item: String, cursor: String?, reading: (@Sendable ([String]) -> Void)? = nil,
                         readUsing: DemandRead? = nil) async throws -> PartFace {
        let request = FaceReadRequest(id: UUID(), key: item, expectedCall: nil, cursor: cursor)
        let result: Result<PartFace, Error>
        do { result = .success(try await presentation(page: id, item: item, request: request, reading: reading, readUsing: readUsing)) }
        catch { result = .failure(error) }
        await settle { await self.releaseItem(page: id, item: request.scope, request: request.id) }
        return try result.get()
    }

    public func presentation(page id: String, item: String, request: FaceReadRequest, reading: (@Sendable ([String]) -> Void)? = nil,
                             readUsing: DemandRead? = nil) async throws -> PartFace {
        let snapshot = try await readPresentation(page: id, item: item, request: request, readUsing: readUsing)
        guard let face = snapshot.face else {
            throw PartCallError(code: "page_unavailable", message: "This item has no face to draw.")
        }
        reading?(snapshot.sources(in: face.sections))
        return face
    }

    func readPresentation(page id: String, item: String, request: FaceReadRequest, readUsing: DemandRead? = nil,
                          refreshing: Bool = false) async throws
        -> PartFaceSnapshot {
        guard !stopped else { throw CancellationError() }
        try Task.checkCancellation()
        guard request.key == item else {
            throw PartCallError(code: "invalid_page_read", message: "The demand's key must name the item its owner is reading.")
        }
        let root = rootPage(id)
        if items[root] == nil || request.expectedCall != nil { _ = await standing(page: root) }
        guard !stopped else { throw CancellationError() }
        let namespace = id + "/" + request.scope
        if refreshing, reads[namespace]?.itemRequest != request.id {
            throw PartCallError(code: "page_read_released", message: "This page demand is no longer held. Open it again to read it.")
        }
        let readGate = gate(namespace)
        reads[namespace]?.itemRequest = request.id
        let source = currentSource(id)
        let snapshot = currentSnapshot(id)
        let native = items[root]
        func reading(_ face: PartFace, sources: [String: [String]] = [:]) throws -> PartFaceSnapshot {
            try Task.checkCancellation()
            var read = PartFaceSnapshot(part: snapshot?.part ?? id, version: snapshot?.version, sourceEpoch: snapshot?.sourceEpoch ?? 0,
                                        status: .ready, face: Self.marked(face, authority), error: nil, owed: snapshot?.owed ?? false)
            read.readingSources = sources
            return read
        }
        return try await readGate.read({
            if let native {
                if let contains = itemClaims[root], (try await contains(item)) == false {
                    throw PartCallError(code: "item_unavailable", message: "The page owner does not supply that item.")
                }
                if let expecting = request.expectedCall {
                    let drawn = snapshot?.drawnFace
                    let read = drawn?.allRows.first(where: { $0.id == item })?.read
                        ?? drawn?.sections.first(where: { $0.id == item })?.more?.read
                    guard expecting.matches(read) else {
                        throw PartCallError(code: "stale_read", message: "This native read changed. Open its current page before reading it.")
                    }
                }
                let read = try await Self.readOffMain { try await native(item, request) }
                return try reading(read.face, sources: read.sources)
            }
            guard let snapshot, let source, snapshot.status == .ready, let version = snapshot.version else {
                if let error = snapshot?.error { throw error }
                throw PartCallError(code: "page_unavailable", message: "Read the \(id) page before opening its items.")
            }
            let keys = try PartFace.Keys(packet: source.input)
            guard let read = keys.rows[item]?.read else {
                throw PartCallError(code: "no_read", message: "The \(id) page declares no item or collection read for \(item).")
            }
            if let expecting = request.expectedCall, !expecting.matches(read) {
                throw PartCallError(code: "stale_read", message: "This read changed. Open its current page before reading it.")
            }
            var args = read.args
            if let cursor = request.cursor { args["cursor"] = .string(cursor) }
            if let anchor = request.anchor { args["anchor"] = .string(anchor) }
            if let query = request.query { args["query"] = .string(query) }
            if let revision = request.revision { args["revision"] = .string(revision) }
            let face = try await projectedRead(.init(read.action, args), page: id, source: source, version: version, keys: keys, readUsing: readUsing)
            return try reading(face.readingSecretStatus(page: namespace))
        }, publish: { snapshot in
            guard !stopped, reads[namespace]?.gate === readGate, reads[namespace]?.itemRequest == request.id else { return }
            itemDemands[namespace] = ItemDemand(page: id, item: item, request: request, snapshot: snapshot)
        })
    }

    public func hasBody(page id: String, item: String) async throws -> Bool {
        let root = rootPage(id)
        if bodies[root] != nil {
            if let contains = bodyClaims[root] { return try await contains(item) }
            return true
        }
        _ = await standing(page: root)
        if currentSnapshot(id)?.drawnFace?.sections.compactMap(\.block).contains(where: { $0.key == item && $0.text != nil }) == true { return true }
        if let face = currentSnapshot(id)?.drawnFace,
           face.allRows.contains(where: { $0.id == item && $0.expands == true })
            || face.sections.contains(where: { $0.id == item && $0.more != nil })
            || (face.detail != nil && face.allRows.contains(where: { row in
                guard let open = row.open, case .page(let page, item: let selected?)? = FaceLink(open) else { return false }
                return page == id && selected == item
            })) { return false }
        guard let source = currentSource(id) else {
            if let error = currentSnapshot(id)?.error { throw error }
            if packets[root] != nil {
                throw PartCallError(code: "page_unread", message: "The \(id) page has not supplied its document declarations. Read the page first.")
            }
            return false
        }
        if source.native { return false }
        return try PartFace.Keys(packet: source.input).rows[item]?.read != nil
    }

    public func body(page id: String, item: String, expecting: PartFace.Call? = nil, revision: String? = nil,
                     reading: (@Sendable ([String]) -> Void)? = nil,
                     readUsing: DemandRead? = nil) async throws -> String {
        func checked(_ text: String, _ actual: String?) throws -> String {
            if let revision, actual != revision {
                throw PartCallError(code: "stale_read", message: "This document changed. Open its current page before reading it.")
            }
            return text
        }
        if let body = bodies[rootPage(id)] {
            let answer = try await body(item)
            return try checked(answer.text, answer.revision)
        }
        _ = await standing(page: rootPage(id))
        if let snapshot = currentSnapshot(id), let section = snapshot.drawnFace?.sections.first(where: { $0.block?.key == item }),
           let text = section.block?.text {
            let words = try checked(text, section.block?.revision)
            reading?(snapshot.sources(in: [section]))
            return words
        }
        guard let snapshot = currentSnapshot(id) else {
            throw PartCallError(code: "page_unread", message: "The \(id) page has not returned its document declarations.")
        }
        if let error = snapshot.error { throw error }
        guard let source = currentSource(id), snapshot.status == .ready else {
            throw PartCallError(code: "page_unavailable", message: "The \(id) page's source is unavailable; its document was not read.")
        }
        let keys = try PartFace.Keys(packet: source.input)
        guard let version = snapshot.version, let read = keys.rows[item]?.read else {
            throw PartCallError(code: "no_body", message: "The \(id) page declares no document read for \(item).")
        }
        if let expecting, !expecting.matches(read) {
            throw PartCallError(code: "stale_read", message: "This document's read changed. Open its current page before reading it.")
        }
        let bound = try await projectedRead(read, page: id, source: source, version: version, keys: keys, readUsing: readUsing)
        guard let block = bound.sections.lazy.compactMap(\.block).first(where: { $0.key == item && $0.kind == "document" }),
              let text = block.text else {
            throw PartCallError(code: "bad_face", message: "The document read completed, but face(input.read) supplied no text for \(item).")
        }
        return try checked(text, block.revision)
    }

    private func projectedRead(_ read: PartFace.Call, page id: String, source: Source, version: String, keys: PartFace.Keys,
                               readUsing: DemandRead?) async throws -> PartFace {
        guard let demandRead = readUsing ?? demandRead, let documentProjection else {
            throw PartCallError(code: "read_unavailable", message: "The page owner has no demand reader.")
        }
        let result = try await demandRead(read)
        try Task.checkCancellation()
        guard case .object(var input) = source.input else {
            throw PartCallError(code: "bad_packet", message: "A page's frozen packet must be an object.")
        }
        input["read"] = result
        let projected = await documentProjection(source.part, .object(input), version)
        try Task.checkCancellation()
        switch projected {
        case .failure(let error): throw error
        case .success(let face):
            guard currentSource(id)?.epoch == source.epoch, currentSnapshot(id)?.version == version else {
                throw PartCallError(code: "stale_read", message: "The page changed while this item was being read. Open its current page.")
            }
            return try face.bound(to: keys, levers: source.levers ?? [], keyLevers: source.keyLevers ?? [])
        }
    }
}
