import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Reading.swift` | What the agent reads of Make: one piece with its versions (what each came from, what was said to have changed), its takes and what the user said of it, a film as one row for a place, a page of the shelf, and the few pieces that match words, a kind or a time, older versions included |

extension MakeStudio {
    public static let kinds = ["picture", "page", "board", "table", "document", "view", "film", "video", "sound", "model", "file"]
    package static let matchesShown = 10

    public func receipt(_ meta: Meta, partsFrom start: Int = 0, said: [String] = []) throws -> JSONValue {
        let newest = meta.versions.last
        var reading = PieceReading(ref: meta.ref, version: newest?.n, name: name(meta))
        reading.for = meta.reason?.purpose
        let rows = try? landings(meta.ref)
        reading.landed = landedWords(meta, rows: rows)
        let byVersion = Dictionary(grouping: rows ?? [], by: \.version)
        func describe(_ version: Version) -> PieceVersion {
            let landed = byVersion[version.n]?.map { PieceLanding(act: $0.act.rawValue, times: $0.times, last: $0.last) }
            return told(version, of: meta, landed: landed)
        }
        let shown = 12
        reading.versions = meta.versions.suffix(shown).map(describe)
        if meta.versions.count > shown { reading.versionsCount = meta.versions.count }
        reading.chosenVersion = meta.chosen
        reading.said = said.isEmpty ? nil : said
        if let takes = meta.takes {
            reading.takes = takes.suffix(shown).map(describe)
            if takes.count > shown { reading.takesCount = takes.count }
        }
        if let newest { tellParts(meta, newest, from: start, in: &reading) }
        return try reading.answer(status: "ok")
    }

    private func told(_ version: Version, of meta: Meta, landed: [PieceLanding]?) -> PieceVersion {
        var changed = version.changed
        if let edited = version.personEditOf, version.n == meta.versions.last?.n, let from = meta.versions.first(where: { $0.n == edited }) {
            changed = self.changed(meta.ref, from: from, to: version) ?? changed
        }
        return PieceVersion(version: version.n, path: url(meta.ref, version).path, created: version.created, changed: changed,
            prompt: version.prompt, model: version.model, madeBy: version.madeBy, madeFrom: version.making.map(told), madeAt: version.origin,
            evidence: version.evidenceAddress(meta.ref), sources: version.kept.map { $0.map { PieceSource(name: $0.name, path: file(of: $0, meta.ref, version).path, from: $0.from) } },
            changedBy: version.hand, personEditOf: version.personEditOf, landed: landed)
    }

    private func tellParts(_ meta: Meta, _ newest: Version, from start: Int, in reading: inout PieceReading) {
        let type = Self.fileType(url(meta.ref, newest))
        guard let form = Form(type: type) else { return }
        do {
            let document = try contents(meta, newest, form: form).document
            let film = type == Reel.type ? table(of: Reel(document)) : nil
            var listed: [JSONValue] = [], size = 0, index = min(max(0, start), document.elements.count)
            while index < document.elements.count, listed.count < 200, size < 12_000 {
                let row = film.map { .string($0.rows[index]) } ?? JSONValue(PartFace.Value.object(document.elements[index].fields))
                size += try row.serialize(pretty: false).count
                listed.append(row)
                index += 1
            }
            reading.parts = listed
            reading.partsCount = document.elements.count
            reading.nextFrom = index < document.elements.count ? index : nil
            reading.columns = film?.columns
            reading.seconds = film?.seconds
            reading.view = document.view.map { JSONValue(PartFace.Value.object($0)) }
        } catch { reading.partsDetail = "Its parts could not be read: \(error.localizedDescription)" }
    }

    public func shelfPage(offset: Int) throws -> JSONValue {
        let refs = try shelfRefs()
        var rows: [(ref: String, created: Date?, meta: Meta?, value: JSONValue)] = []
        for ref in refs ?? [] where ref != Self.tableRef {
            do {
                let (meta, latest) = try shelfMember(ref)
                rows.append((ref, try Self.created(latest), meta, .null))
            } catch let issue as Refusal where issue.reason == Self.unshown { continue }
            catch {
                rows.append((ref, nil, nil, .object(["ref": .string(ref), "status": .string("unavailable"),
                    "path": .string(folder(ref).appendingPathComponent("meta.json").path), "detail": .string(error.localizedDescription),
                    "next_call": .object(["page": .string("make"), "item": .string(ref)])])))
            }
        }
        rows.sort {
            switch ($0.created, $1.created) {
            case let (left?, right?) where left != right: return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.ref < $1.ref
            }
        }
        let items = try rows.map { row -> JSONValue in
            guard let piece = row.meta.flatMap(shelfRow) else { return row.value }
            return .object(try piece.fields())
        }
        let state = JSONValue.string(refs == nil ? "not_created" : "read")
        let digest = try JSONValue.array([state, .array(items)]).serializedSHA256()
        let start = min(max(0, offset), rows.count), end = start + min(25, rows.count - start)
        return .object(["status": .string("ok"), "page": .string("make"), "version": .string("make@" + digest.prefix(12)),
            "items": .array(Array(items[start..<end])),
            "read_state": state,
            "total": .int(Int64(rows.count)), "count": .int(Int64(end - start)), "offset": .int(Int64(start)),
            "unavailable_count": .int(Int64(rows.count { $0.created == nil })),
            "find": .string("make.read {find:\"words\", kind:\"\(Self.kinds.joined(separator: "|"))\", since, until} finds a piece by what it is called or was asked for."),
            "has_more": .bool(end < rows.count), "next_offset": end < rows.count ? .int(Int64(end)) : .null,
            "next_call": end < rows.count ? .object(["page": .string("make"), "args": .object(["offset": .int(Int64(end))])]) : .null])
    }

    package struct Match {
        package let meta: Meta
        package let version: Version
        package let created: Date
        let byName: Bool
    }

    package func matches(_ words: String, kind: String?, since: Date?, until: Date?,
                         accepting: (URL, Version) -> Bool = { _, _ in true }) throws
        -> (matches: [Match], unread: [StudioPiece]) {
        let asked = words.split(whereSeparator: \.isWhitespace).map { String($0).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        var found: [Match] = [], unread: [StudioPiece] = []
        for ref in try shelfRefs() ?? [] where ref != Self.tableRef {
            try Task.checkCancellation()
            let meta: Meta
            do { meta = try shelfMember(ref).meta }
            catch let issue as Refusal where issue.reason == Self.unshown { continue }
            catch {
                unread.append(StudioPiece(ref: ref, detail: error.localizedDescription))
                continue
            }
            let called = (name(meta) + " " + ref).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            let matching = meta.versions.last { version in
                let file = url(ref, version)
                guard accepting(file, version) else { return false }
                let type = Self.fileType(file)
                if let kind, Self.kind(type: type) != kind { return false }
                guard let created = NativeTimestampFormat.parseISO8601(version.created), since.map({ created >= $0 }) ?? true,
                      until.map({ created < $0 }) ?? true else { return false }
                if asked.isEmpty { return true }
                let said = [called, meta.reason?.words, version.filename, version.prompt, Self.kindWord(type: type), type].compactMap { $0 }.joined(separator: " ")
                    .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                return asked.allSatisfy(said.contains)
            }
            guard let matching, let created = NativeTimestampFormat.parseISO8601(matching.created) else { continue }
            found.append(Match(meta: meta, version: matching, created: created, byName: !asked.isEmpty && asked.allSatisfy(called.contains)))
        }
        return (found, unread)
    }

    package func find(_ words: String, kind: String?, since: Date?, until: Date?, most: Int) throws -> JSONValue {
        let (matches, unread) = try self.matches(words, kind: kind, since: since, until: until)
        let found = matches.sorted { $0.byName != $1.byName ? $0.byName : $0.created > $1.created }
        let items = found.prefix(most).compactMap { match -> StudioPiece? in
            guard var row = shelfRow(match.meta) else { return nil }
            row.matchedVersion = match.version.n
            row.matchedPath = url(match.meta.ref, match.version).path
            row.askedFor = match.version.prompt.map { PartFace.oneLine($0, limit: 160) }
            return row
        }
        var reading = PieceReading(items: items, total: found.count)
        if found.isEmpty, unread.isEmpty { reading.detail = "Nothing in Make matches that. Use fewer words, or read page:make for the whole shelf." }
        if found.count > most { reading.detail = "More match than are shown: add a word, a kind or a time." }
        if !unread.isEmpty { reading.unread = unread }
        return try reading.answer(status: "ok")
    }

    private static func kind(type: String) -> String {
        switch kindWord(type: type) {
        case "Whiteboard": "board"
        case let word: word.lowercased()
        }
    }

    private static func created(_ version: Version) throws -> Date {
        guard let created = NativeTimestampFormat.parseISO8601(version.created) else {
            throw Refusal(reason: "invalid_metadata", message: "The newest version's created timestamp is not an ISO-8601 date.")
        }
        return created
    }

    private func shelfRow(_ meta: Meta) -> StudioPiece? {
        guard let latest = meta.versions.last else { return nil }
        let file = url(meta.ref, latest)
        var row = StudioPiece(ref: meta.ref, version: latest.n, path: file.path)
        row.name = name(meta)
        row.kind = Self.kind(type: Self.fileType(file))
        row.filename = latest.filename ?? latest.file
        row.created = latest.created
        row.versionCount = meta.versions.count
        row.madeBy = latest.madeBy
        row.personEditOf = latest.personEditOf
        return row
    }
}
