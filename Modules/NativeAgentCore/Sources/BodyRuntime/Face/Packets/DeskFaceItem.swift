import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DeskFaceItem.swift` | The selected Desk item's canonical details, dependencies, pursuit, notes and references as Desk packet facts; `DeskPieceShelf`, the Make records of only the pieces its items and the table name |

extension NativeAgentEngine {
    @concurrent public func tableTextReadings(for face: PartFace?, includeStandingTable: Bool) async -> [String: PartFace.TableReading] {
        let sections = face?.sections.filter {
            $0.block?.isTableSlice == true || (includeStandingTable && $0.block?.isStandingTable == true)
        } ?? []
        guard !sections.isEmpty else { return [:] }
        do {
            let studio = MakeStudio(dataRoot: dataRoot)
            let newest = try studio.readMeta(MakeStudio.tableRef)?.versions.last
            let board = try newest.map { try studio.board(MakeStudio.tableRef, $0) } ?? BoardDocument()
            let items = try? await DeskStore(dataRoot: dataRoot).liveState().items
            try Task.checkCancellation()
            let facts = ToolDispatcher.tableReading(board, items: items, dataRoot: dataRoot, metadata: studio.readMeta, described: studio.described)
            let sourceReading = Self.named(facts.document, facts.signerNames)
            let prepared = try await Parts(root: dataRoot).prepareFace(id: "native-desk.table-text", input: .object([
                "reading": sourceReading,
                "cards": .object(facts.cards.mapValues { Self.named($0, facts.signerNames) }),
                "signers": .object(facts.signerNames.mapValues(JSONValue.string)),
            ]))
            guard let reading = prepared.value.objectValue?["reading"],
                  let cards = prepared.value.objectValue?["cards"]?.objectValue,
                  let signers = prepared.value.objectValue?["signers"]?.objectValue else { return [:] }
            let faceReading = PartFace.Value(reading), faceCards = cards.mapValues(PartFace.Value.init)
            let signerNames = signers.compactMapValues(\.stringValue)
            let original = PartFace.Value(sourceReading)
            var bySelection: [Set<String>?: PartFace.TableReading] = [:]
            return sections.reduce(into: [:]) { readings, section in
                let ids = section.block?.ids
                let selection = ids.map { Set($0) }
                if let table = bySelection[selection] {
                    readings[section.id] = table
                } else {
                    let table = PartFace.tableReading(board, version: newest?.n ?? 0, reading: original,
                        cards: faceCards, sliceIDs: ids, signerNames: signerNames, displayReading: faceReading)
                    let safe = PartFace.TableReading(sourceBoundary: table.sourceBoundary.map(NativeAgentSecretRedactor.redactText),
                        words: NativeAgentSecretRedactor.redactText(table.words))
                    bySelection[selection] = safe
                    readings[section.id] = safe
                }
            }
        } catch { return [:] }
    }

    func deskSelectedFacts(_ snapshot: DeskPageSnapshot, selected: String?, pieces: DeskPieceShelf, chosen: String?,
                           readingSources: inout [String: [String]]) -> JSONValue {
        guard let handle = selected else { return .null }
        let now = snapshot.now
        if handle.hasPrefix("execution:") {
            let id = String(handle.dropFirst("execution:".count))
            guard let job = snapshot.agentJobs.items.first(where: { $0.id == id }) else {
                return .object(["kind": .string("execution"), "id": .string(id), "found": .bool(false),
                                "unavailable": faceText(snapshot.agentJobs.unavailableReason)])
            }
            return deskWorkFacts(job, now: now, readingSources: &readingSources)
        }
        guard let item = snapshot.items.first(where: { $0.handle == handle }) else {
            return .object(["kind": .string("item"), "handle": .string(handle), "found": .bool(false),
                            "unavailable": faceText(snapshot.deskUnavailable)])
        }
        var plan = JSONValue.null
        if let sequenced = snapshot.plan.byHandle[item.handle] {
            let blockers: [JSONValue] = sequenced.effectiveBlockers.map { blocker -> JSONValue in
                let source = snapshot.items.first { $0.handle == blocker }
                return .object(["handle": .string(blocker), "alias": faceText(source?.alias), "title": faceText(source?.title)])
            }
            plan = .object(["done": .int(Int64(sequenced.doneCount)), "total": .int(Int64(sequenced.totalCount)),
                            "blockers": .array(blockers), "cycle": .bool(sequenced.blockedByCycle), "deferred": .bool(sequenced.isDeferred)])
        }
        let progress: JSONValue = item.progress.map { measured -> JSONValue in
            .object(["done": .int(Int64(measured.done)), "total": .int(Int64(measured.total)), "note": faceText(measured.note)])
        } ?? .null
        let names = AgentScreen.names(dataRoot)
        let authors = ["owner": names.person, "agent": names.agent, "system": "System"]
        let notes: [JSONValue] = item.notes.map { note -> JSONValue in
            .object(["text": .string(note.text), "at": .string(note.ts), "author": faceText(note.author.flatMap { authors[$0] })])
        }
        let refs: [JSONValue] = item.refs.map { ref -> JSONValue in
            let target: (text: String, label: String) = switch DeskRefAffordance.action(for: ref) {
            case .open(let url, let named): (url, named)
            case .copy(let copied, let named): (copied, named)
            }
            return .object(["id": .string(ref.refId), "priority": .int(Int64(ref.priority)), "label": .string(target.label),
                            "text": .string(target.text)])
        }
        let studio = MakeStudio(dataRoot: dataRoot)
        let opened: [JSONValue] = item.refs.compactMap { ref in
            guard let facts = pieces.facts(ref, studio: studio, opened: true) else { return nil }
            let fields = facts.objectValue
            if let made = DeskPiece.makeRef(ref), let peer = pieces.metadata[made]?.versions.last?.peerID,
               fields?["text"]?.stringValue?.isEmpty == false
                || fields?["table"]?.objectValue?["first"]?.stringValue?.isEmpty == false {
                readingSources["piece:" + ref.refId] = ["peer:" + peer]
            }
            return facts
        }
        let rest = ChatTurnSteering.liveSessions(dataRoot: dataRoot).contains(item.workSession) ? nil : OwnWork.rest(item)
        let onBoard = snapshot.boardItems.contains { $0.handle == handle }
        let timing = MyQueueReady.deskTiming(item, at: snapshot.now)
        let aim: JSONValue = item.status.isTerminal ? .null : item.aim?.json ?? .null
        return .object([
            "kind": .string("item"), "handle": .string(item.handle), "found": .bool(true), "onBoard": .bool(onBoard),
            "alias": .string(item.alias), "itemKind": .string(item.kind.rawValue), "status": .string(item.status.rawValue),
            "project": .string(item.project), "origin": .string(item.origin.rawValue), "title": .string(item.title),
            "updatedAt": .string(item.updatedAt), "summary": faceText([timing, rest, item.summary].compactMap { $0 }.joined(separator: "\n").trimmedNonEmpty), "assignee": faceText(item.assignee),
            "progress": progress, "blockedReason": faceText(item.blockedReason), "waitingOn": faceText(item.waitingOn), "waitIssue": faceText(DeskWaitReading.waitIssue(item, dataRoot: dataRoot)),
            "requiresOwnerInput": .bool(snapshot.board?.onUser.contains(item.handle) == true), "plan": plan,
            "deferAt": faceText(item.deferUntil.flatMap(DeskSequencing.parseDeferStamp).map(NativeTimestampFormat.fractionalZulu)),
            "nextUp": .bool(onBoard && snapshot.plan.nextUp(in: snapshot.boardItems).contains(item.handle)),
            "chosen": faceText(chosen), "pursuit": deskPursuitFacts(item), "aim": aim, "notes": .array(notes), "refs": .array(refs), "pieces": .array(opened),
            "vetoable": .bool(onBoard && Self.vetoable(item)),
        ])
    }

    private func deskPursuitFacts(_ item: DeskItem) -> JSONValue {
        guard DeskBoardLayout.isPursuitLaneItem(item), !item.status.isTerminal else { return .null }
        guard let pursuit = item.pursuit else { return .object(["state": .string("unavailable")]) }
        return .object([
            "state": .string("available"), "why": .string(pursuit.why), "lastWorkedAt": faceText(pursuit.lastWorkedAt),
        ])
    }
}

struct DeskPieceShelf: Sendable {
    let loaded: Bool
    let fault: String?
    let incomplete: [String: String]
    let made: Bool
    let metadata: [String: MakeStudio.Meta]
    let measures: [String: MakeStudio.Measure]
    let names: [String: String]
    let table: Result<(version: Int, document: BoardDocument), any Error>

    @concurrent static func read(_ make: MakeStudio.Shelf, items: [DeskItem], dataRoot: URL) async -> DeskPieceShelf {
        let studio = MakeStudio(dataRoot: dataRoot)
        let table = Result<(version: Int, document: BoardDocument), any Error> {
            guard let newest = try studio.readMeta(MakeStudio.tableRef)?.versions.last else { return (0, BoardDocument()) }
            return (newest.n, try studio.board(MakeStudio.tableRef, newest))
        }
        var refs = Set(items.lazy.flatMap(\.refs).compactMap { DeskPiece.makeRef($0) })
        if case .success(let board) = table {
            refs.formUnion(board.document.elements.compactMap { $0.string("piece").flatMap { DeskPiece.makeRef(address: $0) } })
        }
        return await MainActor.run { [refs] in
            make.start()
            let metadata = make.metadata(of: refs)
            let measures = metadata.compactMapValues { meta in meta.versions.last.map { make.measure(meta.ref, $0) } }
            let names = metadata.mapValues { meta in MakeStudio.name(meta) { make.measure(meta.ref, $0) } }
            return DeskPieceShelf(loaded: make.loaded, fault: make.fault, incomplete: make.incomplete,
                                  made: make.newest != nil, metadata: metadata, measures: measures,
                                  names: names, table: table)
        }
    }

    func standingTable(_ items: [DeskItem]?, dataRoot: URL, selectedItem: String?, sliceOnly: Bool) -> JSONValue {
        var facts: [String: JSONValue] = ["ref": .string(MakeStudio.tableRef), "version": .string("0")]
        guard loaded else { facts["reason"] = .string("Reading the table…"); return .object(facts) }
        do {
            let (version, document) = try table.get()
            facts["version"] = .string(String(version))
            let slice: [String]? = selectedItem.flatMap { selectedItem in
                let selected = Set(document.elements.filter { $0.string("item") == selectedItem }.map(\.id))
                guard !selected.isEmpty else { return nil }
                var included = selected
                for arrow in document.elements where arrow.type == "arrow" {
                    if let from = arrow.string("from"), let to = arrow.string("to") {
                        if selected.contains(from) { included.insert(to) }
                        if selected.contains(to) { included.insert(from) }
                    }
                }
                let ids = document.elements.filter { included.contains($0.id) }.map(\.id)
                return ids.count <= 64 && ids.allSatisfy(PartFace.Block.isTableSliceID) ? ids : nil
            }
            if sliceOnly && slice == nil { return .object(facts) }
            let studio = MakeStudio(dataRoot: dataRoot)
            let reading = ToolDispatcher.tableReading(document, items: items, dataRoot: dataRoot, metadata: { ref in
                let meta = metadata[ref]
                if let reason = incomplete[ref] ?? fault, meta?.versions.last == nil { throw BoardDocument.Unreadable(message: reason) }
                return meta
            }, described: { meta, version in
                let type = version == meta.versions.last ? measures[meta.ref]?.type : nil
                return (names[meta.ref] ?? meta.ref, type ?? MakeStudio.fileType(studio.url(meta.ref, version)))
            })
            let shown = NativeAgentEngine.named(reading.document, reading.signerNames)
            let cards = reading.cards.mapValues { NativeAgentEngine.named($0, reading.signerNames) }
            let faceReading = PartFace.Value(shown), faceCards = cards.mapValues(PartFace.Value.init)
            if let ids = slice {
                facts["slice"] = .object(["ids": .array(ids.map(JSONValue.string)), "reading": .string(PartFace.tableReading(
                        document, version: version, reading: faceReading, cards: faceCards,
                        sliceIDs: ids, signerNames: reading.signerNames).text)])
            }
            if sliceOnly { return .object(facts) }
            let overview = PartFace.tableReading(document, version: version, reading: faceReading,
                cards: faceCards, signerNames: reading.signerNames)
            facts["reading"] = .string(overview.text)
            facts["elements"] = shown.objectValue?["elements"]
            facts["card_pairs"] = .array(cards.sorted { $0.key < $1.key }.map { .array([.string($0.key), $0.value]) })
            facts["source_boundary"] = overview.sourceBoundary.map(JSONValue.string)
        } catch { facts["reason"] = .string("The table could not be read: " + error.localizedDescription) }
        return .object(facts)
    }

    func facts(_ ref: DeskRef, studio: MakeStudio, opened: Bool) -> JSONValue? {
        guard case .url(_, let label) = ref.kind, let made = DeskPiece.makeRef(ref) else { return nil }
        var fields: [String: JSONValue] = ["id": .string(ref.refId), "ref": .string(made), "title": faceText(label), "state": .string("ready"),
            "reason": .null, "what": .null, "leaf": .null, "versions": .null, "version": .null, "newestAt": .null]
        guard let meta = metadata[made], let newest = meta.versions.last, let measure = measures[made] else {
            if let reason = incomplete[made] ?? fault {
                fields["state"] = .string("unavailable")
                fields["reason"] = .string(reason)
            } else { fields["state"] = .string(loaded ? "missing" : "waiting") }
            return .object(fields)
        }
        let file = studio.url(made, newest)
        let type = measure.type
        let kind = EngineFaceWorkProjection.makeKind(type: type)
        let isText = MakeStudio.textTypes.contains(type)
        let delimiter = SheetTable.delimiter(type: type)
        let board = BoardDocument.isBoard(type: type)
        if label == nil { fields["title"] = .string(names[made] ?? made) }
        fields["what"] = .string(board ? "board" : type == BoardDocument.viewType ? "view" : type == Reel.type ? "film" : delimiter != nil ? "sheet" : isText ? "document" : kind == "image" || type == "svg" ? "picture"
            : kind == "web" ? "page" : "file")
        fields["leaf"] = .string(board ? "board" : kind == "file" || type == Reel.type ? "preview" : kind)
        fields["versions"] = .int(Int64(meta.versions.count))
        fields["version"] = .string(String(newest.n))
        fields["newestAt"] = faceText(NativeTimestampFormat.parseISO8601(newest.created).map(NativeTimestampFormat.fractionalZulu))
        guard opened else { return .object(fields) }
        if let delimiter {
            do { fields["table"] = try Self.table(file, delimiter: delimiter) }
            catch { fields["reason"] = .string("I couldn't read its table: " + error.localizedDescription) }
            return .object(fields)
        }
        guard isText || board else { return .object(fields) }
        do {
            let read = try Self.words(file)
            fields["text"] = .string(read.text)
            fields["textCut"] = .bool(read.cut)
            fields["format"] = .string(["md", "markdown"].contains(type) ? "markdown" : "plain")
        } catch { fields["reason"] = .string("I couldn't read its words: " + error.localizedDescription) }
        return .object(fields)
    }

    static func table(_ file: URL, delimiter: Unicode.Scalar) throws -> JSONValue {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
        guard size <= MakePreviewFace.wordsLimit else {
            throw PartCallError(code: "table_too_large", message: "it is over 2 MB, so it opens only in Make")
        }
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        let table = SheetTable(text, delimiter: delimiter)
        var first = table
        first.rows = Array(table.rows.prefix(8))
        var shown = Data(first.text.utf8.prefix(4096))
        while !shown.isEmpty, String(data: shown, encoding: .utf8) == nil { shown.removeLast() }
        return .object(["rows": .int(Int64(table.rows.count)), "columns": .int(Int64(table.width)),
                        "first": .string(String(decoding: shown, as: UTF8.self)),
                        "file": .string(file.lastPathComponent)])
    }

    static func words(_ file: URL) throws -> (text: String, cut: Bool) {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let limit = PartFace.Block.inlineByteLimit
        let cut = data.count > limit
        var bytes = data.prefix(limit)
        for _ in 0..<4 {
            if let text = String(data: bytes, encoding: .utf8) { return (text, cut) }
            guard cut, !bytes.isEmpty else { break }
            bytes = bytes.dropLast()
        }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }
}
