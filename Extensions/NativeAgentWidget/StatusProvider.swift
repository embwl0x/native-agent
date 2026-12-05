import Foundation
import WidgetKit
// Blueprint: | `StatusProvider.swift` | Widget timeline with activity expiration |

@available(macOS 27, *)
struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: .now, content: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(StatusEntry.read())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let entry = StatusEntry.read()
        var entries = [entry]
        if let expiry = entry.snapshot?.activityExpiresAt, expiry > entry.date {
            entries.append(StatusEntry(date: expiry, content: entry.content))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}
