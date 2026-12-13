import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ForPerson+Reading.swift` | What ForPerson's reading holds: open matters and Inbox rows not put away whatever their age, then the 500 most recently touched settled rows and 500 of delivery traffic, chosen in one read at launch and kept incrementally; every matter born from one source, read whole |

extension ForPerson {
    public static func unfinished(_ matter: Experience) -> Bool {
        matter.outcome == nil && matter.owes["decide"]?.phase.isSettled == true && matter.face?.row?.tone == .failed
    }

    static func held(_ matter: Experience) -> Bool {
        matter.isOpen || isRow(matter) && ([.unread, .read].contains(reading(matter)) || unfinished(matter))
    }

    static func initialReading(_ store: isolated ExperienceStore) throws -> (reading: [Experience], open: [Experience]) {
        let open = try store.open(addressedTo: person)
        let address = Experience.addressSpellings(person)
        let since = NativeTimestampFormat.fractionalZulu(Date().addingTimeInterval(-horizon))
        let addressed = "x.id IN (SELECT experience_id FROM experience_address WHERE address IN (?, ?) OR address IS NULL)"
        let face = """
            COALESCE((SELECT json_extract(f.event, '$.face._0') FROM event f WHERE f.experience_id = x.id \
            AND json_extract(f.event, '$.face') IS NOT NULL ORDER BY f.seq DESC LIMIT 1), json_extract(x.born, '$.face'))
            """
        let failed = "json_extract(\(face), '$.row.tone') = 'failed'"
        let decide = "json_extract(x.born, '$.owes.decide') IS NOT NULL"
        let thread = """
            (EXISTS (SELECT 1 FROM json_each(x.born, '$.owes') o WHERE json_extract(o.value, '$.to') GLOB 'telegram:*' \
            OR json_extract(o.value, '$.to') GLOB 'slack:*' OR json_extract(o.value, '$.to') GLOB 'conversation:*') \
            OR COALESCE(json_extract(\(face), '$.row.open'), '') GLOB 'chat:?*')
            """
        let row = "(\(decide) OR \(failed) OR NOT \(thread))"
        let outcome = "EXISTS (SELECT 1 FROM event g WHERE g.experience_id = x.id AND json_extract(g.event, '$.outcome') IS NOT NULL)"
        let outstanding = "\(row) AND NOT \(outcome) AND (NOT (\(decide)) OR \(failed))"
        let touched = "COALESCE(x.updated_at, x.at)"
        func recent(_ kind: String) -> String {
            "SELECT x.id FROM experience x WHERE \(addressed) AND NOT x.open AND \(touched) > ? AND \(kind) ORDER BY \(touched) DESC LIMIT ?"
        }
        let matching = """
            experience.id IN (SELECT x.id FROM experience x WHERE \(addressed) AND NOT x.open AND \(outstanding)) \
            OR experience.id IN (\(recent("\(row) AND NOT (\(outstanding))"))) OR experience.id IN (\(recent("NOT \(row)")))
            """
        let arguments: StatementArguments = [address.current, address.earlier, address.current, address.earlier, since, bound,
                                             address.current, address.earlier, since, bound]
        let rest = try store.database().read {
            try ExperienceStore.fold($0, matching: matching, arguments: arguments,
                                     order: "COALESCE(experience.updated_at, experience.at), experience.id")
        }
        return (open + rest, open)
    }

    public func matters(from source: String) async throws -> [Experience] {
        try await Self.born(from: source, in: ExperienceStore.at(root))
    }

    private static func born(from source: String, in store: isolated ExperienceStore) throws -> [Experience] {
        let address = Experience.addressSpellings(person)
        return try store.database().read {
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
