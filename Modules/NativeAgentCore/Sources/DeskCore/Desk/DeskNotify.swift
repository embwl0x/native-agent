import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `DeskNotify.swift` | Desk notification facts from indexed items and direct blockers, native consent and locked settlement against the current feed |

public struct DeskNotificationProposal: Codable, Sendable {
    public struct Notification: Codable, Sendable {
        public let handle: String
        public let title: String
        public let body: String
        public let level: String
        public let observedUpdatedAt: String
        public let oneTimeAnnouncement: Bool
    }
    public struct Nag: Codable, Sendable {
        public let handle: String
        public let title: String
        public let body: String
    }
    public let notifications: [Notification]
    public let nags: [Nag]
    public let digest: [String]
    public let digestTitle: String
    public let digestBody: String
    public let consume: [String]
    public let openWindow: Bool
    public let deadline: Double?
}

public struct DeskNotificationRead: Sendable {
    public let state: DeskState
    public let config: DeskNagConfig
    public let now: Date
    public let unmute: Bool
    private let positions: [String: Int]
    private static let closeIsNews: TimeInterval = 2 * 86_400

    public static func read(dataRoot: URL, now: Date, unmute: Bool = false) async throws -> Self {
        let store = DeskStore(dataRoot: dataRoot)
        let state = try await store.now
        let config = try await DeskNagConfigStore(dataRoot: dataRoot).loadChecked()
        let positions = Dictionary(uniqueKeysWithValues: state.items.indices.map { (state.items[$0].handle, $0) })
        return Self(state: state, config: config, now: now, unmute: unmute, positions: positions)
    }

    private func observation(_ item: DeskItem, parked: Bool) -> DeskNagObservation {
        DeskNagObservation(updatedAt: item.updatedAt,
            effectiveBlockerCount: DeskSequencing.directBlockers(of: item, lookup: self.item).count,
            deferElapsed: !parked)
    }

    package func item(_ handle: String) -> DeskItem? { positions[handle].map { state.items[$0] } }

    public var input: JSONValue { input(for: state.items) }

    package var pendingInput: JSONValue? {
        var needed = Set<String>()
        for item in state.items {
            let reminder = config.enabled && !item.status.isTerminal && config.scopeEnabled(for: item)
            guard reminder || !endIsHistory(item) && notificationConsent(item) != nil else { continue }
            var current: DeskItem? = item
            while let row = current, needed.insert(row.handle).inserted {
                current = row.parent.flatMap { self.item($0) }
            }
        }
        if needed.isEmpty {
            guard config.enabled, config.muteStamp != nil
                || config.observed.keys.contains(where: { positions[$0] == nil })
                || config.ledger.keys.contains(where: { positions[$0] == nil }) else { return nil }
        }
        return input(for: state.items.filter { needed.contains($0.handle) })
    }

    private func input(for rows: [DeskItem]) -> JSONValue {
        func seconds(_ date: Date?) -> JSONValue { date.map { .double($0.timeIntervalSince1970) } ?? .null }
        var facts: [String: JSONValue] = [:]
        let items = rows.map { item -> JSONValue in
            let parked = parking(item)
            facts[item.handle] = .object([
                "updated": seconds(DeskClock.parseISO(item.updatedAt)),
                "closed": seconds(closed(item)),
                "last": seconds(item.notify.lastNotifiedAt.flatMap(DeskClock.parseISO)),
                "lastSet": .bool(item.notify.lastNotifiedAt != nil),
                "cooldown": item.notify.cooldown.flatMap(DeskPage.parseDuration).map(JSONValue.double) ?? .null,
                "staleAfter": item.cadence.staleAfter.flatMap(DeskPage.parseDuration).map(JSONValue.double) ?? .null,
                "deferred": .bool(DeskSequencing.isDeferred(item, now: now)),
                "parked": .bool(parked.parked), "until": seconds(parked.until),
                "blockers": .int(Int64(observation(item, parked: parked.parked).effectiveBlockerCount)),
                "scoped": .bool(config.scopeEnabled(for: item)),
            ])
            return .object([
                "handle": .string(item.handle), "alias": .string(item.alias),
                "title": .string(item.title), "project": .string(item.project),
                "status": .string(item.status.rawValue), "updatedAt": .string(item.updatedAt),
                "parent": item.parent.map(JSONValue.string) ?? .null,
                "waitingOn": item.waitingOn.map(JSONValue.string) ?? .null,
                "notify": item.notify.toJSON(includingRequest: false),
            ])
        }
        return .object([
            "availability": .string("ready"), "mode": .string(unmute ? "unmute" : "tick"),
            "now": .double(now.timeIntervalSince1970), "items": .array(items),
            "facts": .object(facts), "config": config.toJSON(),
            "graphDepth": .int(Int64(deskMaxGraphDepth)), "myQueue": .string(MyQueue.project),
            "muteSet": .bool(config.muteStamp != nil),
            "muteEnd": seconds(config.muteEnd),
        ])
    }

    public func validate(_ proposal: DeskNotificationProposal) throws {
        func unique(_ handles: [String]) -> Bool { Set(handles).count == handles.count }
        guard unique(proposal.notifications.map(\.handle)), unique(proposal.nags.map(\.handle)),
              unique(proposal.consume), proposal.deadline.map({ $0.isFinite && $0 > now.timeIntervalSince1970 }) ?? true,
              (!unmute || proposal.openWindow),
              !proposal.openWindow || unmute || (config.enabled && config.muteHasElapsed(now: now)) else { throw InvalidProposal() }
        for notification in proposal.notifications {
            guard let item = item(notification.handle),
                  notification.observedUpdatedAt == item.updatedAt,
                  !parking(item).parked,
                  let level = NotifyLevel(rawValue: notification.level), [.direct, .urgent].contains(level),
                  let ceiling = notificationConsent(item)?.level, level != .urgent || ceiling == .urgent,
                  notification.oneTimeAnnouncement == item.notify.isExplicitOnly else { throw InvalidProposal() }
        }
        for nag in proposal.nags {
            guard config.enabled, !config.isMuted(now: now), !proposal.openWindow,
                  let item = item(nag.handle),
                  !parking(item).parked,
                  !item.status.isTerminal, item.project != MyQueue.project, config.scopeEnabled(for: item),
                  config.ledger[item.handle] != config.windowId,
                  proposal.consume.contains(item.handle) else { throw InvalidProposal() }
        }
        for handle in proposal.consume {
            guard let item = item(handle), !item.status.isTerminal,
                  config.scopeEnabled(for: item),
                  unmute || config.enabled && (!config.isMuted(now: now) || proposal.openWindow) else { throw InvalidProposal() }
        }
    }

    public func commit(_ proposal: DeskNotificationProposal, dataRoot: URL, digestAccepted: Bool = false) async throws -> DeskNagConfig {
        try validate(proposal)
        try Task.checkCancellation()
        let store = DeskStore(dataRoot: dataRoot)
        return try await DurableFiles.withFileLock(store.opsPath) {
            try Task.checkCancellation()
            let currentState = try await store.now
            guard currentState.items == state.items else { throw ChangedRead() }
            if !unmute && (!config.enabled
                || proposal.openWindow && !proposal.digest.isEmpty && !digestAccepted) {
                guard try await DeskNagConfigStore(dataRoot: dataRoot).loadChecked() == config else { throw ChangedRead() }
                return config
            }
            return try await DeskNagConfigStore(dataRoot: dataRoot).updating { current in
                try Task.checkCancellation()
                guard current == config else { throw ChangedRead() }
                var next = current
                let awaitingDelivery = Set(proposal.nags.map(\.handle))
                for handle in proposal.consume where !awaitingDelivery.contains(handle) {
                    if let item = item(handle) { next.observed[handle] = observation(item, parked: parking(item).parked) }
                }
                next.observed = next.observed.filter { positions[$0.key] != nil }
                next.ledger = next.ledger.filter { positions[$0.key] != nil }
                if proposal.openWindow { next = next.unmuted() }
                return (next, ())
            }.config
        }
    }

    public func recordNagDelivery(_ nag: DeskNotificationProposal.Nag, dataRoot: URL) async throws {
        guard let item = item(nag.handle) else { throw InvalidProposal() }
        let observed = observation(item, parked: parking(item).parked)
        _ = try await DeskNagConfigStore(dataRoot: dataRoot).updating { current in
            guard current.windowId == config.windowId,
                  current.observed[nag.handle] == config.observed[nag.handle] else { throw ChangedRead() }
            var next = current
            next.observed[nag.handle] = observed
            next.ledger[nag.handle] = config.windowId
            return (next, ())
        }
    }

    public struct ChangedRead: LocalizedError {
        public var errorDescription: String? { "Desk notification sources changed before commit; this proposal was not published." }
    }
    private struct InvalidProposal: LocalizedError {
        var errorDescription: String? { "The Desk notification proposal exceeds its native consent or source bounds; this proposal was not published." }
    }

    private func endIsHistory(_ item: DeskItem) -> Bool {
        guard item.status.isTerminal else { return false }
        guard let closed = closed(item) else { return true }
        return now.timeIntervalSince(closed) > Self.closeIsNews
    }

    private func closed(_ item: DeskItem) -> Date? {
        item.closedAt.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap(DeskClock.parseISO)
    }

    package func notificationConsent(_ item: DeskItem) -> NotifyPolicy? {
        if let last = item.notify.lastNotifiedAt.flatMap(DeskClock.parseISO) {
            let revision = item.status.isTerminal ? closed(item) : DeskClock.parseISO(item.updatedAt)
            guard !item.notify.isExplicitOnly, let revision, revision > last else { return nil }
        }
        if [.direct, .urgent].contains(item.notify.level) { return item.notify }
        guard item.notify.level == .quiet, item.notify.on.isEmpty,
              item.notify.cooldown?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return nil }
        var parent = item.parent
        var seen: Set<String> = [item.handle]
        while let handle = parent, seen.count <= deskMaxGraphDepth, seen.insert(handle).inserted {
            guard let ancestor = self.item(handle) else { return nil }
            if [.direct, .urgent].contains(ancestor.notify.level) {
                return ancestor.notify.isExplicitOnly ? nil : ancestor.notify
            }
            parent = ancestor.parent
        }
        return nil
    }

    private func parking(_ item: DeskItem) -> (parked: Bool, until: Date?) {
        var current: DeskItem? = item
        var seen: Set<String> = []
        var until: Date?
        while let row = current, seen.count < deskMaxGraphDepth, seen.insert(row.handle).inserted {
            if DeskSequencing.isDeferred(row, now: now) {
                guard let raw = row.deferUntil, let end = DeskSequencing.parseDeferStamp(raw), end > now else { return (true, nil) }
                until = max(until ?? end, end)
            }
            current = row.parent.flatMap(self.item)
        }
        if current != nil { return (true, nil) }
        return (until != nil, until)
    }
}
