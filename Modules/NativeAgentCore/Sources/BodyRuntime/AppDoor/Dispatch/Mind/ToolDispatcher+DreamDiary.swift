import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ToolDispatcher+DreamDiary.swift` | `ToolDispatcher`: `impl_dream_diary_read` |

extension ToolDispatcher {


    static let dreamDiaryDefaultWeeks = 8
    static let dreamDiaryMaximumWeeks = 52
    static let dreamDiaryScanLimit = 365
    static let dreamDiaryQueryDefaultLimit = 10
    static let dreamDiaryQueryMaximumLimit = 25
    static let dreamDiaryExcerptCharacters = 120

    func impl_dream_diary_read(input: DreamDiaryReadArgs, reach: Reach) async throws -> JSONValue {
        let reader = DreamDiary(dataRoot: dataRoot)
        if let key = input.date.trimmedNonEmpty {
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
                let missing = DiaryNight(date: key, note: "no diary entry for \(key) — you did not dream that night, or the night was never written")
                return try DreamDiaryAnswer(night: missing, found: false).answer(status: "ok")
            }
            let night = DiaryNight(date: held.entry.date, text: held.entry.content, archived: held.rested)
            return try DreamDiaryAnswer(night: night, found: true).answer(status: "ok")
        }

        let scan = reach.rows(nil, usual: Self.dreamDiaryScanLimit, most: Self.dreamDiaryScanLimit)
        let listing: DreamDiary.Listing
        do {
            listing = try await reader.listEntriesChecked(limit: scan)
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

        if let needle = input.query.trimmedNonEmpty {
            let limit = reach.rows(input.limit, usual: Self.dreamDiaryQueryDefaultLimit, most: Self.dreamDiaryQueryMaximumLimit)
            let matched = entries.filter {
                ($0.content ?? "").range(of: needle, options: .caseInsensitive) != nil
            }
            var spent = 0
            let shown = try reach.told(matched.prefix(limit), spent: &spent) { entry in
                DiaryNight(date: entry.date, text: entry.content, archived: listing.rested.contains(entry.date))
            }
            return try DreamDiaryAnswer(entries: shown, matched: matched.count, scanned: entries.count, hasMore: matched.count > shown.count)
                .answer(status: "ok")
        }

        let weeksAsked = reach.rows(input.weeks, usual: Self.dreamDiaryDefaultWeeks, most: Self.dreamDiaryMaximumWeeks)
        let allWeeks = Self.dreamDiaryWeeks(entries, rested: listing.rested)
        var shown = Array(allWeeks.prefix(weeksAsked))
        if let limit = input.limit, limit > 0 {
            var left = limit
            shown = shown.compactMap { week in
                guard left > 0 else { return nil }
                let trimmed = DreamDiaryAnswer.Week(week: week.week, entries: Array(week.entries.prefix(left)))
                left -= trimmed.entries.count
                return trimmed
            }
        }
        let listed = shown.reduce(0) { $0 + $1.entries.count }
        return try DreamDiaryAnswer(weeks: shown, entriesListed: listed, entriesTotal: listing.totalEntries,
                                    hasMore: listed < entries.count || listing.totalEntries > scan).answer(status: "ok")
    }

    private static func dreamDiaryIndexRow(_ entry: DreamEntry, rested: Set<String>) -> DiaryNight {
        let night = entry.night
        return DiaryNight(date: entry.date,
            firstLine: String((night.latest.map { $0.title ?? $0.firstLine } ?? "").prefix(dreamDiaryExcerptCharacters)),
            dreams: night.dreams.count > 1 ? night.dreams.map { .init(title: $0.title ?? $0.firstLine, dreamtAgainAt: $0.dreamtAgainAt) } : nil,
            archived: rested.contains(entry.date))
    }

    private static func dreamDiaryWeeks(
        _ entries: [DreamEntry],
        rested: Set<String>,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [DreamDiaryAnswer.Week] {
        DreamDiaryWeeks.weeks(entries, now: now, calendar: calendar).map { week in
            DreamDiaryAnswer.Week(week: week.title, entries: week.entries.map { dreamDiaryIndexRow($0, rested: rested) })
        }
    }
}
