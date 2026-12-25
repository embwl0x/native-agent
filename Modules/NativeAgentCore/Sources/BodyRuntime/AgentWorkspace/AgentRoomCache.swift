import Synchronization
import Foundation
// Blueprint: | `AgentRoomCache.swift` | Session-scoped room bindings with bounded lasting item names and current-draw verbs |

final class AgentRoomCache<Value: Sendable>: Sendable {
    private typealias Rooms = [String: (at: Date, values: [String: Value], order: [String], dropped: [String])]
    private let rooms = Mutex<Rooms>([:])
    private let entryLimit = 512
    private let lasting: Bool

    init(lasting: Bool = false) { self.lasting = lasting }

    private func prune(_ rooms: inout Rooms, _ now: Date) {
        if !lasting { rooms = rooms.filter { now.timeIntervalSince($0.value.at) <= 1800 } }
        while rooms.count > 128, let oldest = rooms.min(by: { $0.value.at < $1.value.at }) {
            rooms.removeValue(forKey: oldest.key)
        }
    }

    func keep(_ root: URL, _ values: [String: Value], room: String, scope: String? = nil) {
        let key = root.standardizedFileURL.path + "\u{0}" + room
        let entries = scope.map { scope in
            Dictionary(uniqueKeysWithValues: values.map { (scope + "\u{0}" + $0.key, $0.value) })
        } ?? values
        rooms.withLock { rooms in
            let now = Date()
            let old = lasting ? rooms[key] : nil
            let items = (old?.values ?? [:]).filter { scope == nil && Self.isItem($0.key) }
            let merged = items.merging(entries) { _, new in new }
            let order = Array(((old?.order ?? []).filter { merged[$0] != nil && entries[$0] == nil }
                + entries.keys.sorted()).suffix(entryLimit))
            let retained = Set(order)
            let removed = Set((old?.values ?? [:]).keys.filter { !Self.isItem($0) && entries[$0] == nil })
            let dropped = Array(((old?.dropped ?? []).filter { entries[$0] == nil && !removed.contains($0) }
                + removed.sorted()).suffix(entryLimit))
            rooms[key] = (now, merged.filter { retained.contains($0.key) }, order, dropped)
            prune(&rooms, now)
        }
    }

    func value(_ root: URL, _ name: String) -> Value? {
        rooms.withLock { rooms in
            prune(&rooms, Date())
            let prefix = root.standardizedFileURL.path + "\u{0}"
            return rooms.lazy.filter { $0.key.hasPrefix(prefix) && $0.value.values[name] != nil }
                .max(by: { $0.value.at < $1.value.at })?.value.values[name]
        }
    }

    func withdrawn(_ root: URL, _ name: String) -> Bool {
        rooms.withLock { rooms in
            prune(&rooms, Date())
            let prefix = root.standardizedFileURL.path + "\u{0}"
            return rooms.contains { $0.key.hasPrefix(prefix) && $0.value.dropped.contains(name) }
        }
    }

    static func isItem(_ name: String) -> Bool { name.split(separator: ".").last.map { Int($0) != nil } ?? false }

    func removeSession(_ key: String) {
        rooms.withLock { rooms in rooms = rooms.filter { !$0.key.hasPrefix(key + "\u{0}") } }
    }
}
