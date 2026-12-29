import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Laying.swift` | The Mac's transcripts laid into the zone: every conversation, every row in its place, only what differs written, and what left the Mac taken out with its files; one laying comes from one reading, let go when it ends, and a conversation that changed meanwhile starts over before anything is taken out; an answer that ended rings the phone in the save that brings it; a row is drawn again only when its place, the drawing's form or anything it was drawn from differs, whatever build drew it, the newest first, and at utility priority while nobody waits for its conversation |

extension ZoneHand {
    private struct Unreadable: Error { let cause: any Error }
    private static let rowsPerPage = 80

    func digest(of message: ZoneMessage) -> String {
        var body = message
        body.times = .init()
        return (try? ZoneThing.text(body)).map(SHA256Hex.of(utf8:)) ?? ZoneStore.Laid.owed
    }

    func layWhatIsOwed(_ road: Road, generation: Int) async throws -> Bool {
        let api = try sync.owner
        var unread: Set<String> = [], indexed = false
        do {
            while isCurrent(generation), self.road === road {
                let awaited = waiting.keys.first { dirty.contains($0) }
                    ?? live.values.first { $0.hasEnded && dirty.contains($0.session) }?.session
                if awaited == nil, isIndexDirty, !indexed {
                    indexed = true
                    isIndexDirty = false
                    do { try await layIndex(api, road) } catch { isIndexDirty = true; throw error }
                    continue
                }
                guard let session = awaited ?? order.first(where: { dirty.contains($0) }) ?? dirty.first else { break }
                dirty.remove(session)
                do { try await lay(session, api, road) }
                catch let error as Unreadable {
                    unread.insert(session)
                    nativeLog("[iCloudBridge] a conversation could not be laid for the phone: %@", error.cause.localizedDescription)
                } catch {
                    dirty.insert(session)
                    throw error
                }
            }
            guard self.road === road else { return false }
            if cleanupDue {
                cleanupDue = false
                if unread.isEmpty {
                    do { try clearUnusedUploads(road) }
                    catch { await note("conversation file cleanup", error) }
                }
                do { try await clearOldLetters(road) } catch { cleanupDue = true; throw error }
            }
            await sync.bridge.recordSendResult(operation: "conversation")
        } catch ZoneFailure.missing {
            try await layAgain(road)
            return false
        }
        if !dirty.isEmpty { wake("lay") }
        dirty.formUnion(unread)
        return !unread.isEmpty
    }

    @MainActor private static func index(_ api: NativeAgentEngine) async throws -> ([ChatSession], ChatSessionNavigation) {
        let sessions = try await api.transcripts.list()
        return (sessions, api.transcripts.navigation(for: sessions))
    }

    private func layIndex(_ api: NativeAgentEngine, _ road: Road) async throws {
        defer { wake("newest") }
        let (sessions, navigation) = try await Self.index(api)
        order = [navigation.anchor?.sessionId].compactMap { $0 }
            + sessions.recentFirst().map(\.id)
        let known = try road.store.laid(in: nil)
        var things: [(ZoneThing, ZoneStore.Laid)] = []
        var names: Set<String> = [], ids: [String] = []
        func add(_ name: String, _ kind: ZoneThing.Kind, _ session: String?, _ body: String) {
            names.insert(name)
            let digest = SHA256Hex.of(utf8: body)
            guard known[name]?.digest != digest else { return }
            things.append((ZoneThing(name: name, kind: kind, pen: .agent, session: session, body: body).sealed(with: road.secret),
                           .init(name: name, digest: digest)))
        }
        for session in sessions {
            ids.append(session.id)
            add(ZoneName.conversation(session.id), .conversation, session.id, try ZoneThing.text(ZoneConversation(session: session)))
        }
        add(ZoneName.order, .order, nil,
            try ZoneThing.text(ZoneOrder(rows: navigation.rows.map(\.session.id), pinned: navigation.pinnedSessionIDs, anchor: navigation.anchor)))
        let present = Set(ids)
        try await save(things, over: known, in: nil, road)
        var leaving = Set(known.keys).subtracting(names)
        for gone in try road.store.laidSessions() where !present.contains(gone) && known[ZoneName.conversation(gone)] != nil {
            let laid = try road.store.laid(in: gone)
            let held = Set(laid.values.filter { $0.extra?.sent != nil && $0.extra?.times.finished == nil }.map(\.name))
            try await save([], removing: laid.keys.filter { !held.contains(ZoneName.holder(of: $0)?.message ?? $0) }, over: laid, in: gone, road)
            try road.store.setNote("laid." + gone, nil)
            if !held.isEmpty { leaving.remove(ZoneName.conversation(gone)) }
        }
        try await save([], removing: Array(leaving), over: known, in: nil, road)
        let revisions = try await api.transcripts.phoneTranscriptRevisions(for: ids)
        let unfinished = try road.store.unfinishedSessions()
        let growing = Set(unfinished.map(\.session))
        for row in unfinished where row.owed && !present.contains(row.session) { dirty.insert(row.session) }
        for (id, laid) in zip(ids, try road.store.laidMarks(for: ids)) {
            if laid == nil || laid != revisions[id].map(mark) || growing.contains(id) { dirty.insert(id) }
        }
    }

    private func mark(_ revision: TranscriptsFacade.PhoneTranscriptRevision) -> String {
        "\(PhoneRow.form) \(revision.generation ?? -1) \(revision.version.flatMap { try? $0.serialize(pretty: false) } ?? "")"
    }

    private func lay(_ session: String, _ api: NativeAgentEngine, _ road: Road) async throws {
        let waiters = waiting.removeValue(forKey: session) ?? []
        let isWaited = !waiters.isEmpty || live.values.contains { $0.session == session }
        laying = session
        defer { laying = nil }
        do {
            if try await layWhole(session, isWaited ? .userInitiated : .utility, api, road) { for waiter in waiters { waiter.resume() } }
            else {
                waiting[session, default: []] += waiters
                dirty.insert(session)
            }
        } catch {
            for waiter in waiters { waiter.resume(throwing: (error as? Unreadable)?.cause ?? error) }
            throw error
        }
    }

    private func layWhole(_ session: String, _ priority: TaskPriority, _ api: NativeAgentEngine, _ road: Road) async throws -> Bool {
        var settled = Set(live.values.filter { $0.session == session && $0.hasEnded }.map(\.name))
        guard try await api.transcripts.readSessionIdentity(session) != nil else {
            let read = try road.store.laid(in: session)
            let over = settled.filter { read[$0]?.digest == ZoneStore.Laid.growing }
            await settleGrowing(over)
            let leaving = read.keys.filter { over.contains(ZoneName.holder(of: $0)?.message ?? $0) }
            try await save(try heldMessages(read, Set(read.keys), session, road), removing: Array(leaving), over: read, in: session, road)
            forgetEnded(in: session, named: settled)
            return true
        }
        let reading: TranscriptsFacade.PhoneReading
        do { reading = try await api.transcripts.phoneReading(safeSessionId: session, keeping: false) }
        catch { throw Unreadable(cause: error) }
        let mark = mark(reading.revision)
        var previous = ""
        let rows = reading.positions.visibleRows.map { row in
            let name = ZoneName.message(NativeAgentEngine.phoneMessageID(row.id), in: session)
            defer { previous = name }
            return (at: row.at, name: name, own: "\(PhoneRow.form) \(row.print)", follows: previous)
        }
        let names = rows.map { $0.name }, present = Set(names)
        let drawn = try road.store.drawn(in: session).compactMapValues { PhoneSources.Drawn($0) }
        let sources: PhoneSources
        do {
            sources = try await api.phoneSources(of: rows.compactMap { row -> (at: Int, drawn: PhoneSources.Drawn)? in
                guard let last = drawn[row.name], last.own == row.own, !last.read.isEmpty else { return nil }
                return (row.at, last)
            }, in: reading)
        } catch { throw Unreadable(cause: error) }
        let read = try road.store.laid(in: session)
        var ledger = read
        let places = places(names, ledger)
        var priorityNames: Set<String> = []
        for answer in live.values where answer.session == session && present.contains(answer.name) && answer.source == "ios" {
            let question = ZoneName.message(answer.run, in: session)
            priorityNames.insert(answer.name)
            priorityNames.insert(question)
            if present.contains(question), var asked = ledger[question], asked.extra?.times.finished == nil {
                var extra = asked.extra ?? ZoneMessage()
                extra.times.finished = answer.times.finished ?? Date()
                asked.extra = extra
                asked.digest = ZoneStore.Laid.owed
                ledger[question] = asked
            }
        }
        var met: Set<String> = []
        var owed = rows.filter { row in
            guard met.insert(row.name).inserted else { return false }
            guard let last = drawn[row.name], last.own == row.own, sources.stands(last), let laid = ledger[row.name] else { return true }
            if let follows = laid.extra?.follows, follows != row.follows { return true }
            return laid.ordinal != places[row.name] || laid.digest == ZoneStore.Laid.owed || laid.digest == ZoneStore.Laid.growing
        }[...]
        let shown = Set(live.values.filter { $0.session == session && !$0.hasEnded }.map(\.name))
        let sent = Set(ledger.values.filter { $0.extra?.sent != nil }.map(\.name))
        let said = Set(ledger.values.filter { $0.name.hasPrefix("m.") && $0.digest != ZoneStore.Laid.growing }.map(\.name))
            .subtracting(sent).subtracting(shown)
        let isCleared = !said.isEmpty && said.isDisjoint(with: present)
        let kept = present.union(shown).union(sent.filter { !isCleared || ledger[$0]?.extra?.times.finished == nil })
        var removing = ledger.keys.filter { !kept.contains(ZoneName.holder(of: $0)?.message ?? $0) }
        removing = removing.filter { sent.contains($0) } + removing.filter { !sent.contains($0) }
        settled.formUnion(present)
        await settleGrowing(present.union(removing))
        try await save(try heldMessages(ledger, kept.subtracting(present), session, road), over: read, in: session, road)
        var first = owed.filter { priorityNames.contains($0.name) }[...]
        if !first.isEmpty { owed = owed.filter { !priorityNames.contains($0.name) }[...] }
        while !owed.isEmpty || !first.isEmpty {
            let batch = first.isEmpty ? owed.suffix(Self.rowsPerPage) : first.suffix(Self.rowsPerPage)
            let records: [(row: ChatMessageRecord, read: [PhoneSources.Source: String]?)]
            do {
                let rows = batch.map { $0.at }
                records = try await Task(priority: priority) { try await api.phoneRecords(rows, of: reading) }.value
            } catch { throw Unreadable(cause: error) }
            guard api.transcripts.stands(reading) else { return false }
            guard records.count == batch.count else {
                throw Unreadable(cause: DeviceSyncError.underlying(message: "\(batch.count - records.count) saved rows were not in what was read."))
            }
            var things: [(ZoneThing, ZoneStore.Laid)] = []
            var files: [(name: String, path: String)] = [], leaving: [String] = []
            var owedSmaller: [(name: String, attachments: [PersistedAttachment])] = []
            for (position, record) in zip(batch, records) {
                let name = position.name
                guard let place = places[name] else { continue }
                var body = ledger[name]?.extra ?? ZoneMessage()
                body.sent = nil
                body.growing = nil
                var row = try PhoneRow.bounded(record.row, of: name, in: wholeWords)
                let manifest = await Self.manifest(body.files, row.metadata?.attachments ?? [], keeping: body.ending?.file,
                                                   of: name, in: wholeWords, laid: read)
                for (operation, error) in manifest.failures { await note(operation, error) }
                if row.metadata?.attachments != nil {
                    row.metadata?.attachments = manifest.shown
                    try PhoneRow.fitPreviews(&row)
                }
                body.row = row
                body.place = place
                body.follows = position.follows
                body.files = manifest.files
                if !manifest.waiting.isEmpty { owedSmaller.append((name, manifest.waiting)) }
                for (index, upload) in manifest.uploads { files.append((ZoneName.file(index, of: name), upload.path)) }
                if let answer = live.values.first(where: { $0.name == name }) {
                    body.times = answer.times
                    body.times.finished = answer.times.finished ?? Date()
                }
                let digest = digest(of: body)
                guard ledger[name]?.digest != digest || ledger[name]?.ordinal != place else { continue }
                var extra = body
                extra.row = nil
                extra.place = nil
                let laid = ZoneStore.Laid(name: name, digest: digest, ordinal: place, extra: extra == ZoneMessage() ? nil : extra)
                ledger[name] = laid
                let at = NativeTimestampFormat.parseISO8601FractionalFirst(row.createdAt) ?? Date()
                things.append((try ZoneThing(name: name, kind: .message, pen: .agent, session: session, body, at: at)
                    .sealed(with: road.secret), laid))
                leaving += try vacated(body.files, of: name, road)
            }
            try await save(things, removing: leaving, over: read, in: session, road)
            for file in files { try owe(file.name, at: file.path, road) }
            for owed in owedSmaller { try oweSmaller(owed.attachments, of: owed.name, in: session, road) }
            try road.store.noteDrawn(zip(batch, records).map { row, record in
                (row.name, record.read.flatMap { PhoneSources.Drawn(own: row.own, read: $0).text })
            })
            if first.isEmpty { owed = owed.dropLast(batch.count) } else { first.removeLast(batch.count) }
        }
        guard api.transcripts.stands(reading) else { return false }
        try await save([], removing: removing, over: read, in: session, road)
        forgetEnded(in: session, named: settled)
        if try road.store.note("laid." + session) != mark { try road.store.setNote("laid." + session, mark) }
        return true
    }

    private func places(_ names: [String], _ ledger: [String: ZoneStore.Laid]) -> [String: Double] {
        var next: [Double?] = [], upcoming: Double?
        for name in names.reversed() {
            next.append(upcoming)
            upcoming = ledger[name]?.ordinal ?? upcoming
        }
        next.reverse()
        var places: [String: Double] = [:], last = 0.0
        for (index, name) in names.enumerated() where places[name] == nil {
            let place: Double
            if let known = ledger[name]?.ordinal, known > last { place = known }
            else if let after = next[index], after > last { place = last + min(1, (after - last) / 2) }
            else { place = last + 1 }
            places[name] = place
            last = place
        }
        return places
    }

    private func heldMessages(_ ledger: [String: ZoneStore.Laid], _ kept: Set<String>, _ session: String,
                              _ road: Road) throws -> [(ZoneThing, ZoneStore.Laid)] {
        try ledger.values.compactMap { held in
            guard var body = held.extra, body.sent != nil, kept.contains(held.name) else { return nil }
            body.place = held.ordinal
            let digest = digest(of: body)
            guard digest != held.digest else { return nil }
            var laid = held
            laid.digest = digest
            return (try ZoneThing(name: held.name, kind: .message, pen: .agent, session: session, body,
                                  at: body.times.pressed ?? Date()).sealed(with: road.secret), laid)
        }
    }

    private func isAwaitedAnswer(_ laid: ZoneStore.Laid, in session: String?) -> Bool {
        if laid.extra?.sent != nil { return laid.extra?.ending != nil }
        guard let answer = live.values.first(where: { $0.name == laid.name && $0.hasEnded }) else { return false }
        return answer.source == "ios" || session == order.first
    }

    private func save(_ things: [(ZoneThing, ZoneStore.Laid)], removing names: [String] = [], over read: [String: ZoneStore.Laid],
                      in session: String?, _ road: Road) async throws {
        var seen: Set<String> = []
        var rest = things[...]
        var leaving = try names.flatMap { self.names(of: $0, try road.store.laid($0)?.laid.extra) }.filter { seen.insert($0).inserted }[...]
        while !rest.isEmpty || !leaving.isEmpty {
            var size = 0, count = 0
            for (thing, _) in rest.prefix(200) {
                size += thing.body.utf8.count
                guard count == 0 || size < 1_200_000 else { break }
                count += 1
            }
            let batch = Array(rest.prefix(count)), out = Array(leaving.prefix(200))
            try await road.transport.saveZone(batch.map(\.0), removing: out, in: road.zone, rings: batch.contains { isAwaitedAnswer($0.1, in: session) })
            guard self.road === road else { throw ZoneFailure.missing }
            try road.store.noteSaved(batch.map(\.1), over: read, removed: out, in: session)
            if !out.isEmpty || batch.contains(where: { $0.1.extra?.files?.contains(where: \.isVacant) == true }) {
                wake("files")
            }
            rest = rest.dropFirst(count)
            leaving = leaving.dropFirst(out.count)
        }
    }
}
