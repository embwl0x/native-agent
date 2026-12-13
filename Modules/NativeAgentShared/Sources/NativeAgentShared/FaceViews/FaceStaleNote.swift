import Foundation
import SwiftUI
// Blueprint: | `FaceStaleNote.swift` | The one word a composition says when a bound read has gone stale: "Stale, as of" its oldest last good answer as a short time, in the trouble ink inside the door's status well, and nothing while every source is fresh |

struct FaceStaleNote: View {
    let stale: [String: String]?
    @Environment(\.faceStyle) private var style

    var body: some View {
        if let words = Self.words(stale) {
            style.well(AnyView(Text(words).font(style.caption).foregroundStyle(style.inks.trouble).lineLimit(1)))
        }
    }

    static func words(_ stale: [String: String]?) -> String? {
        guard let stale, !stale.isEmpty else { return nil }
        guard let oldest = stale.values.filter({ !$0.isEmpty }).sorted().first, let when = FaceStaleNote.when(oldest) else { return "Stale" }
        return "Stale, as of " + when
    }

    static func when(_ iso: String) -> String? {
        guard let date = UserDisplayFormatters.parseISOTimestamp(iso) else { return nil }
        return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func merged(_ all: [[String: String]?]) -> [String: String]? {
        var merged: [String: String] = [:]
        for (index, entry) in all.enumerated() {
            for (field, at) in entry ?? [:] { merged["\(index).\(field)"] = at }
        }
        return merged.isEmpty ? nil : merged
    }
}
