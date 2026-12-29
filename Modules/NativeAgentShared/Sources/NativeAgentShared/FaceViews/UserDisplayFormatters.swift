import Synchronization
import Foundation
// Blueprint: | `UserDisplayFormatters.swift` | Shared timestamp, path and compact duration display; timestamp parsing is cached |

public enum UserDisplayFormatters {
    public static func tildifyPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }


    private static let fractionalISO = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plainISO = Date.ISO8601FormatStyle()
    private static let timestampParseCache = TimestampParseCache(capacity: 16_384)

    public static func parseISOTimestamp(_ iso: String) -> Date? {
        let scalars = iso.unicodeScalars
        let bare = scalars.first.map { !CharacterSet.whitespaces.contains($0) } == true
            && scalars.last.map { !CharacterSet.whitespaces.contains($0) } == true
        let trimmed = bare ? iso : iso.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return timestampParseCache.value(for: trimmed) {
            (try? fractionalISO.parse(trimmed)) ?? (try? plainISO.parse(trimmed))
        }
    }

    public static func humanizeDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "" }
        if seconds < 10 { return unsafe String(format: "%.1fs", seconds) }
        guard let total = Int(exactly: seconds.rounded()) else { return "" }
        if total < 60 { return "\(total)s" }
        if total < 3600 {
            let s = total % 60
            return s == 0 ? "\(total / 60)m" : "\(total / 60)m \(s)s"
        }
        let m = (total % 3600) / 60
        return m == 0 ? "\(total / 3600)h" : "\(total / 3600)h \(m)m"
    }
}

private final class TimestampParseCache: Sendable {
    private enum Entry {
        case date(Date)
        case invalid

        var date: Date? {
            if case .date(let date) = self { return date }
            return nil
        }
    }

    private let capacity: Int
    private struct State {
        var entries: [String: Entry] = [:]
        var order: [String] = []
        var oldest = 0
    }
    private let state = Mutex(State())

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    func value(for key: String, load: () -> Date?) -> Date? {
        if let entry = state.withLock({ $0.entries[key] }) { return entry.date }
        let loaded = load()
        return state.withLock { state in
            if let raced = state.entries[key] { return raced.date }
            state.entries[key] = loaded.map(Entry.date) ?? .invalid
            if state.order.count < capacity {
                state.order.append(key)
            } else {
                state.entries.removeValue(forKey: state.order[state.oldest])
                state.order[state.oldest] = key
                state.oldest = (state.oldest + 1) % capacity
            }
            return loaded
        }
    }
}
