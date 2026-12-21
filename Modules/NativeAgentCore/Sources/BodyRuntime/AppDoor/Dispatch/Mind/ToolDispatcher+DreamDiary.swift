
import Foundation
import PersistenceCore
// Blueprint: | `ToolDispatcher+DreamDiary.swift` | `ToolDispatcher`: `impl_dream_diary_read`, `dreamDiaryEntryJSON` |

extension ToolDispatcher {


    static let dreamDiaryDefaultWeeks = 8
    static let dreamDiaryMaximumWeeks = 52
    static let dreamDiaryScanLimit = 365
    static let dreamDiaryQueryDefaultLimit = 10
    static let dreamDiaryQueryMaximumLimit = 25
    static let dreamDiaryExcerptCharacters = 120
    static let dreamDiaryEntryCharacters = 20_000

    func impl_dream_diary_read(input: DreamDiaryReadArgs) async throws -> JSONValue {
        let reader = DreamDiary(dataRoot: dataRoot)

        if let rawDate = nonblankDoorText(input.date),
           !rawDate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let key = rawDate.trimmingCharacters(in: .whitespacesAndNewlines)
            let held: (entry: DreamEntry, rested: Bool)?
            do {
                held = try await reader.getEntryResult(key)
            } catch {
                let said = "the dream for \(key) could not be read just now — this is a read "
                    + "failure, not a night you did not dream"
                return .object([
                    "status": .string("error"),
                    "date": .string(key),
                    "note": .string(said),
                    "reason": .string(said + " (\(error.localizedDescription))"),
                ])
            }
            guard let held else {
                return .object([
                    "status": .string("ok"),
                    "found": .bool(false),
                    "date": .string(key),
                    "note": .string("no diary entry for \(key) — you did not dream that night, or the night was never written"),
                ])
            }
            return .object(Self.dreamDiaryEntryJSON(held.entry, archived: held.rested))
        }

        let listing: DreamDiary.Listing
        do {
            listing = try await reader.listEntriesChecked(limit: Self.dreamDiaryScanLimit)
        } catch {
            let said = "your dreams could not be read just now — this is a read failure, "
                + "not an empty diary, so do not say you have no entries"
            return .object([
                "status": .string("error"),
                "note": .string(said),
                "reason": .string(said + " (\(error.localizedDescription))"),
            ])
        }
        let entries = listing.entries

        if let rawQuery = nonblankDoorText(input.query),
           !rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needle = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let limit = max(1, min(
                Self.dreamDiaryQueryMaximumLimit,
                input.limit ?? Self.dreamDiaryQueryDefaultLimit))
            let matched = entries.filter {
                ($0.content ?? "").range(of: needle, options: .caseInsensitive) != nil
            }
            let shown = Array(matched.prefix(limit))
            return .object([
                "status": .string("ok"),
                "query": .string(needle),
                "entries": .array(shown.map { entry in
                    .object(Self.dreamDiaryEntryJSON(entry, archived: listing.rested.contains(entry.date)))
                }),
                "returned": .int(Int64(shown.count)),
                "matched": .int(Int64(matched.count)),
                "has_more": .bool(matched.count > shown.count),
                "scanned": .int(Int64(entries.count)),
            ])
        }

        let weeksAsked = max(1, min(
            Self.dreamDiaryMaximumWeeks,
            input.weeks ?? Self.dreamDiaryDefaultWeeks))
        let allWeeks = Self.dreamDiaryWeeks(entries, rested: listing.rested)
        var shown = Array(allWeeks.prefix(weeksAsked))
        if let limit = input.limit, limit > 0 {
            var left = limit
            shown = shown.compactMap { week in
                guard left > 0 else { return nil }
                let trimmed = DreamDiaryWeekGroup(title: week.title, rows: Array(week.rows.prefix(left)))
                left -= trimmed.count
                return trimmed
            }
        }
        let listed = shown.reduce(0) { $0 + $1.count }
        return .object([
            "status": .string("ok"),
            "weeks": .array(shown.map { week in
                .object([
                    "week": .string(week.title),
                    "entries": .array(week.rows),
                ])
            }),
            "weeks_returned": .int(Int64(shown.count)),
            "weeks_requested": .int(Int64(weeksAsked)),
            "entries_listed": .int(Int64(listed)),
            "entries_total": .int(Int64(listing.totalEntries)),
            "has_more": .bool(listed < entries.count || listing.totalEntries > Self.dreamDiaryScanLimit),
        ])
    }


    struct DreamDiaryWeekGroup {
        let title: String
        let rows: [JSONValue]
        var count: Int { rows.count }
    }

    static func dreamDiaryEntryJSON(_ entry: DreamEntry, archived: Bool) -> [String: JSONValue] {
        let text = entry.content ?? ""
        let bounded = String(text.prefix(dreamDiaryEntryCharacters))
        var out: [String: JSONValue] = [
            "status": .string("ok"),
            "found": .bool(true),
            "date": .string(entry.date),
            "archived": .bool(archived),
            "text": .string(bounded),
        ]
        if bounded.count < text.count {
            out["truncated"] = .bool(true)
            out["truncated_note"] = .string(
                "entry is longer than \(dreamDiaryEntryCharacters) characters; the rest is held, not shown here")
        }
        return out
    }

    static func dreamDiaryIndexRow(_ entry: DreamEntry, rested: Set<String>) -> JSONValue {
        let night = entry.night
        var row: [String: JSONValue] = [
            "date": .string(entry.date),
            "first_line": .string(String((night.latest.map { $0.title ?? $0.firstLine } ?? "")
                .prefix(dreamDiaryExcerptCharacters))),
            "archived": .bool(rested.contains(entry.date)),
        ]
        if night.dreams.count > 1 {
            row["dreams"] = .array(night.dreams.map { dream in
                var fields: [String: JSONValue] = ["title": .string(dream.title ?? dream.firstLine)]
                if let at = dream.dreamtAgainAt { fields["dreamt_again_at"] = .string(at) }
                return .object(fields)
            })
        }
        return .object(row)
    }

    static func dreamDiaryWeeks(
        _ entries: [DreamEntry],
        rested: Set<String>,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [DreamDiaryWeekGroup] {
        DreamDiaryWeeks.weeks(entries, now: now, calendar: calendar).map { week in
            DreamDiaryWeekGroup(title: week.title, rows: week.entries.map { dreamDiaryIndexRow($0, rested: rested) })
        }
    }
}
