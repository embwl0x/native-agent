import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ForPerson+Reading.swift` | What ForPerson's reading holds: open matters, what the user does not know yet and Inbox rows not put away whatever their age, then the 500 most recently touched settled rows and 500 of delivery traffic, chosen in one read at launch and kept incrementally; every matter born from one source, read whole |

extension ForPerson {
    public static func unfinished(_ matter: Experience) -> Bool {
        matter.outcome == nil && matter.owes["decide"]?.phase.isSettled == true && matter.face?.row?.tone == .failed
    }

    static func held(_ matter: Experience) -> Bool {
        let reading = reading(matter)
        return matter.isOpen || reading == .unread || isRow(matter) && (reading == .read || unfinished(matter))
    }

    static func confirmAlerts(_ members: [Experience], in store: isolated ExperienceStore) throws -> [Experience] {
        let key = Door.phone.key
        var confirmed: [Experience] = []
        for member in members {
            let primary = alert(member)
            guard primary != member.id, let owed = member.owes[key], owed.phase == .outcomeUnknown,
                  let attempt = owed.attempt, !attempt.isEmpty,
                  let receipt = try store.standing(primary)?.owes[key], receipt.phase == .accepted,
                  receipt.evidence?.source == phoneReceipts, receipt.evidence?.id.lowercased() == phoneEvent(primary),
                  let current = try store.standing(member.id), current.owes[key] == owed else { continue }
            confirmed.append(current)
        }
        guard !confirmed.isEmpty else { return [] }
        return try store.write(moved: { $0 }) { db in
            try confirmed.compactMap { member in
                let owed = member.owes[key]
                let change = ExperienceStore.Change.obligation(key: key, phase: .accepted, attempt: owed?.attempt, evidence: owed?.evidence)
                return try ExperienceStore.append([change], to: member.id, from: member, in: db)
            }
        }
    }

    static func initialReading(_ store: isolated ExperienceStore) throws -> (reading: [Experience], open: [Experience], days: Days) {
        var open = try store.open(addressedTo: person)
        if try !confirmAlerts(open, in: store).isEmpty { open = try store.open(addressedTo: person) }
        let address = Experience.addressSpellings(person)
        let since = NativeTimestampFormat.fractionalZulu(Date().addingTimeInterval(-horizon))
        let addressed = "x.id IN (SELECT experience_id FROM experience_address WHERE address IN (?, ?) OR address IS NULL)"
        let face = """
            COALESCE((SELECT json_extract(f.event, '$.face._0') FROM event f WHERE f.experience_id = x.id \
            AND json_extract(f.event, '$.face') IS NOT NULL ORDER BY f.seq DESC LIMIT 1), json_extract(x.born, '$.face'))
            """
        let matching = """
            experience.id IN (
            WITH born AS MATERIALIZED (
                SELECT x.id, COALESCE(x.updated_at, x.at) AS touched,
                    EXISTS (SELECT 1 FROM event g WHERE g.experience_id = x.id AND json_extract(g.event, '$.outcome') IS NOT NULL) AS settled,
                    (SELECT json_extract(g.event, '$.known._0') FROM event g WHERE g.experience_id = x.id
                        AND json_extract(g.event, '$.known') IS NOT NULL ORDER BY g.seq LIMIT 1) AS first_known,
                    json_extract(x.born, '$.owes.decide') IS NOT NULL AS decide, \(face) AS face,
                    (json_type(x.born, '$.notice.inbox') IS NOT NULL OR json_type(x.born, '$.notice.onReturn') IS NOT NULL) AS inbox,
                    (json_type(x.born, '$.notice.requested') IS NOT NULL AND json_type(x.born, '$.owes."deliver:conversation"') IS NOT NULL) AS requested_copy,
                    EXISTS (SELECT 1 FROM json_each(x.born, '$.owes') o WHERE json_extract(o.value, '$.to') GLOB 'telegram:*'
                        OR json_extract(o.value, '$.to') GLOB 'slack:*' OR json_extract(o.value, '$.to') GLOB 'conversation:*') AS told
                FROM experience x WHERE \(addressed) AND NOT x.open
            ), faced AS MATERIALIZED (
                SELECT *, first_known IS NOT NULL AS known, COALESCE(json_extract(first_known, '$.onToday'), 0) AS on_today,
                    COALESCE(json_extract(first_known, '$.by') = 'seen', 0) AS seen, COALESCE(json_extract(face, '$.row.tone') = 'failed', 0) AS failed FROM born
            ), matter AS MATERIALIZED (
                SELECT id, touched, is_row, CASE WHEN is_row THEN NOT settled AND (NOT decide OR failed)
                    ELSE NOT settled AND NOT known END AS held
                FROM (SELECT *, on_today OR CASE WHEN json_extract(face, '$.from') = '\(finishedPiece)' THEN seen ELSE
                    (inbox OR decide OR failed OR (requested_copy AND COALESCE(json_extract(face, '$.from'), '') = 'intention')
                    OR NOT (told OR COALESCE(json_extract(face, '$.row.open'), '') GLOB 'chat:?*')) END AS is_row FROM faced)
            )
            SELECT id FROM matter WHERE held
            UNION ALL SELECT id FROM (SELECT id FROM matter WHERE touched > ? AND is_row AND NOT held ORDER BY touched DESC LIMIT ?)
            UNION ALL SELECT id FROM (SELECT id FROM matter WHERE touched > ? AND NOT is_row ORDER BY touched DESC LIMIT ?))
            """
        let arguments: StatementArguments = [address.current, address.earlier, since, bound, since, bound]
        let (rest, days) = try store.database().read { db in
            let rest = try ExperienceStore.fold(db, matching: matching, arguments: arguments,
                                                order: "COALESCE(experience.updated_at, experience.at), experience.id")
            var days = Days()
            let heard = try Row.fetchCursor(db, sql: "SELECT id, born, updated_at FROM experience WHERE kind = 'heard' ORDER BY at DESC")
            while days.earlier == nil, let row = try heard.next() {
                do { days.include(try ExperienceStore.birth(row)) }
                catch { ExperienceStore.log("Unreadable heard row: %@", error.localizedDescription) }
            }
            return (rest, days)
        }
        return (open + rest, open, days)
    }

    public func matters(from source: String) async throws -> [Experience] {
        let address = Experience.addressSpellings(Self.person)
        return try await ExperienceStore.at(root).reading {
            try ExperienceStore.fold($0, matching: """
                json_extract(experience.born, '$.face.from') = ? \
                AND experience.id IN (SELECT experience_id FROM experience_address WHERE address IN (?, ?) OR address IS NULL)
                """, arguments: [source, address.current, address.earlier], order: "experience.at, experience.id")
        }
    }

    struct Windows: Sendable {
        private var rows: [Key] = []
        private var traffic: [Key] = []

        private struct Key: Comparable, Sendable {
            let touched: String
            let id: String
            init(_ matter: Experience) {
                touched = matter.updatedAt ?? matter.at
                id = matter.id
            }
            static func < (left: Key, right: Key) -> Bool { (left.touched, left.id) < (right.touched, right.id) }
        }

        mutating func remove(_ matter: Experience) {
            guard !ForPerson.held(matter) else { return }
            let key = Key(matter)
            if ForPerson.isRow(matter) { Self.remove(key, from: &rows) } else { Self.remove(key, from: &traffic) }
        }

        mutating func admit(_ matter: Experience) -> String? {
            guard !ForPerson.held(matter) else { return nil }
            let key = Key(matter)
            return ForPerson.isRow(matter) ? Self.admit(key, into: &rows) : Self.admit(key, into: &traffic)
        }

        private static func admit(_ key: Key, into window: inout [Key]) -> String? {
            window.insert(key, at: position(of: key, in: window))
            return window.count > ForPerson.bound ? window.removeFirst().id : nil
        }

        private static func remove(_ key: Key, from window: inout [Key]) {
            let at = position(of: key, in: window)
            if at < window.count, window[at] == key { window.remove(at: at) }
        }

        private static func position(of key: Key, in window: [Key]) -> Int {
            var low = 0, high = window.count
            while low < high {
                let middle = (low + high) / 2
                if window[middle] < key { low = middle + 1 } else { high = middle }
            }
            return low
        }
    }
}
