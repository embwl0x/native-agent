import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `ExperienceStore+Held.swift` | What the record holds in memory: open and recent experience, births and the model-call mark. A commit's rows are taken into it, each in its place, and told to who reads them; a write that failed or whose end isn't known, or another file in the record's place, empties it |

extension ExperienceStore {
    public struct Moved: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
        public let rows: [Experience]

        public static func makeNotification(_ message: Self) -> Notification {
            Notification(name: name, object: nil, userInfo: ["rows": message.rows])
        }

        package static func touches(_ notification: Notification, _ cares: (Experience) -> Bool) -> Bool {
            touches(notification.userInfo?["rows"] as? [Experience] ?? [], cares)
        }

        static func touches(_ rows: [Experience], _ cares: (Experience) -> Bool) -> Bool { rows.isEmpty || rows.contains(where: cares) }
    }

    struct ThinkingWatermark: Equatable, Sendable { let generation: UInt64 }

    struct ExperienceCirculation: Sendable {
        static let recent = 64
        private(set) var projection: [Experience]
        private(set) var open: [Experience]
        let unreadable: [Unreadable]

        init(_ folded: Folded) {
            projection = folded.experiences.sorted { ($0.updatedAt ?? $0.at) > ($1.updatedAt ?? $1.at) }
            open = folded.open
            unreadable = folded.unreadable
        }

        mutating func take(_ row: Experience) {
            projection.removeAll { $0.id == row.id }
            let moved = row.updatedAt ?? row.at
            projection.insert(row, at: projection.firstIndex { ($0.updatedAt ?? $0.at) <= moved } ?? projection.endIndex)
            if row.isOpen { open.place(row) } else { open.removeAll { $0.id == row.id } }
            if projection.count > Self.recent, let past = projection[Self.recent...].firstIndex(where: { past in !past.isOpen }) {
                projection.remove(at: past)
            }
        }
    }

    struct CachedBirths: Sendable {
        let after: Date
        let since: String
        var rows: Folded
        var count: Int { rows.experiences.count + rows.unreadable.count }

        mutating func take(_ row: Experience) {
            if row.at > since { rows.experiences.place(row) }
        }
    }

    struct Held: Sendable {
        var gap: String? { owedGap ?? databaseGap }
        var owedGap: String?
        var databaseGap: String?
        var experiences: UInt64 = 0
        var llmCalls: UInt64 = 0
        var circulation: ExperienceCirculation?
        var births: [[Experience.Kind]: CachedBirths] = [:]

        mutating func take(_ row: Experience) {
            if circulation?.unreadable.isEmpty == false { circulation = nil }
            circulation?.take(row)
            for kinds in births.keys where kinds.contains(row.kind) { births[kinds]?.take(row) }
        }

        mutating func empty() {
            experiences &+= 1
            llmCalls &+= 1
            circulation = nil
            births.removeAll()
        }
    }

    nonisolated var gap: String? { held.withLock { $0.gap } }

    nonisolated func opening() async throws {
        if !ready.load(ordering: .acquiring) { _ = try await database() }
    }

    @concurrent nonisolated func reading<T: Sendable>(_ body: @Sendable (Database) throws -> T) async throws -> T {
        try await opening()
        return try readRecorded(body)
    }

    nonisolated func hold(since experiences: UInt64, _ put: (inout Held) -> Void) {
        held.withLock { state in
            if state.gap == nil, state.experiences == experiences { put(&state) }
        }
    }

    func take(_ rows: [Experience], llmCalls: Bool) {
        held.withLock { state in
            if llmCalls { state.llmCalls &+= 1 }
            guard !rows.isEmpty else { return }
            state.experiences &+= 1
            for row in rows { state.take(row) }
        }
    }

    @discardableResult
    func committed() -> Bool {
        let (changed, owed) = held.withLock { state in
            defer { state.databaseGap = nil }
            return (state.databaseGap != nil && state.owedGap == nil, state.owedGap != nil)
        }
        if changed { tell([]) }
        return owed
    }

    func failed(_ cause: String) {
        guard held.withLock({ state in
            state.empty()
            defer { state.databaseGap = cause }
            return state.databaseGap != cause && state.owedGap == nil
        }) else { return }
        tell([])
    }

    nonisolated var owedGap: String? { held.withLock { $0.owedGap } }

    func reportDebt(_ cause: String?) {
        guard held.withLock({ state in
            guard state.owedGap != cause else { return false }
            state.empty()
            state.owedGap = cause
            return true
        }) else { return }
        if let cause { Self.log("experience writes: %@", cause) }
        tell([])
    }

    nonisolated func thinkingWatermark() -> ThinkingWatermark? {
        held.withLock { $0.gap == nil ? ThinkingWatermark(generation: $0.llmCalls) : nil }
    }
}

private extension [Experience] {
    mutating func place(_ row: Experience) {
        if let index = firstIndex(where: { $0.id == row.id }) { self[index] = row }
        else { insert(row, at: (lastIndex { $0.at <= row.at }).map { $0 + 1 } ?? startIndex) }
    }
}
