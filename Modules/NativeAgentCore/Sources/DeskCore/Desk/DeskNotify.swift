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
    private let facts: [String: (parking: (parked: Bool, until: Date?), observed: DeskNagObservation)]
    private var allowsAutomaticReminders: Bool { config.enabled }

    public static func read(dataRoot: URL, now: Date, unmute: Bool = false) async throws -> Self {
        let store = DeskStore(dataRoot: dataRoot)
        let state = try await DurableFiles.withFileLock(store.opsPath) {
            try await store.replayedStateUnlocked(remember: true)
        }
        let config = try await DeskNagConfigStore(dataRoot: dataRoot).loadChecked()
        let positions = Dictionary(uniqueKeysWithValues: state.items.indices.map { (state.items[$0].handle, $0) })
        func lookup(_ handle: String) -> DeskItem? { positions[handle].map { state.items[$0] } }
        let facts = Dictionary(uniqueKeysWithValues: state.items.map { item in
            let parked = Self.parking(item, now: now, lookup: lookup)
            return (item.handle, (parking: parked, observed: DeskNagObservation(updatedAt: item.updatedAt,
                effectiveBlockerCount: DeskSequencing.directBlockers(of: item, lookup: lookup).count,
                deferElapsed: !parked.parked)))
        })
        return Self(state: state, config: config, now: now, unmute: unmute, positions: positions, facts: facts)
    }

    package func item(_ handle: String) -> DeskItem? { positions[handle].map { state.items[$0] } }

    public var input: JSONValue {
        func seconds(_ date: Date?) -> JSONValue { date.map { .double($0.timeIntervalSince1970) } ?? .null }
        var facts: [String: JSONValue] = [:]
        let items = state.items.map { item -> JSONValue in
            let parked = self.facts[item.handle]?.parking
            facts[item.handle] = .object([
                "updated": seconds(DeskClock.parseISO(item.updatedAt)),
                "closed": seconds(item.closedAt.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap(DeskClock.parseISO)),
                "last": seconds(item.notify.lastNotifiedAt.flatMap(DeskClock.parseISO)),
                "lastSet": .bool(item.notify.lastNotifiedAt != nil),
                "cooldown": item.notify.cooldown.flatMap(DeskPage.parseDuration).map(JSONValue.double) ?? .null,
                "staleAfter": item.cadence.staleAfter.flatMap(DeskPage.parseDuration).map(JSONValue.double) ?? .null,
                "deferred": .bool(DeskSequencing.isDeferred(item, now: now)),
                "parked": .bool(parked?.parked == true), "until": seconds(parked?.until),
                "blockers": .int(Int64(self.facts[item.handle]?.observed.effectiveBlockerCount ?? 0)),
                "scoped": .bool(config.scopeEnabled(for: item)),
            ])
            return .object([
                "handle": .string(item.handle), "alias": .string(item.alias),
                "title": .string(item.title), "project": .string(item.project),
                "status": .string(item.status.rawValue), "updatedAt": .string(item.updatedAt),
                "parent": item.parent.map(JSONValue.string) ?? .null,
                "waitingOn": item.waitingOn.map(JSONValue.string) ?? .null,
                "notify": item.notify.toJSON(),
            ])
        }
        var policyConfig = config
        policyConfig.enabled = unmute ? config.enabled : allowsAutomaticReminders
        return .object([
            "availability": .string("ready"), "mode": .string(unmute ? "unmute" : "tick"),
            "now": .double(now.timeIntervalSince1970), "items": .array(items),
            "facts": .object(facts), "config": policyConfig.toJSON(),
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
              !proposal.openWindow || unmute || (allowsAutomaticReminders && config.muteHasElapsed(now: now)) else { throw InvalidProposal() }
        for notification in proposal.notifications {
            guard let item = item(notification.handle),
                  notification.observedUpdatedAt == item.updatedAt,
                  facts[item.handle]?.parking.parked == false,
                  let level = NotifyLevel(rawValue: notification.level), [.direct, .urgent].contains(level),
                  let ceiling = notificationConsent(item), level != .urgent || ceiling == .urgent,
                  notification.oneTimeAnnouncement == item.notify.isExplicitOnly else { throw InvalidProposal() }
            if let last = item.notify.lastNotifiedAt.flatMap(DeskClock.parseISO) {
                let revision = item.status.isTerminal
                    ? item.closedAt.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap(DeskClock.parseISO) : DeskClock.parseISO(item.updatedAt)
                guard !item.notify.isExplicitOnly, let revision, revision > last else { throw InvalidProposal() }
            }
        }
        for nag in proposal.nags {
            guard allowsAutomaticReminders, !config.isMuted(now: now), !proposal.openWindow,
                  let item = item(nag.handle),
                  facts[item.handle]?.parking.parked == false,
                  !item.status.isTerminal, item.project != MyQueue.project, config.scopeEnabled(for: item),
                  config.ledger[item.handle] != config.windowId,
                  proposal.consume.contains(item.handle) else { throw InvalidProposal() }
        }
        for handle in proposal.consume {
            guard let item = item(handle), !item.status.isTerminal,
                  config.scopeEnabled(for: item),
                  unmute || allowsAutomaticReminders && (!config.isMuted(now: now) || proposal.openWindow) else { throw InvalidProposal() }
        }
    }

    public func commit(_ proposal: DeskNotificationProposal, dataRoot: URL, digestAccepted: Bool = false) async throws -> DeskNagConfig {
        try validate(proposal)
        try Task.checkCancellation()
        let store = DeskStore(dataRoot: dataRoot)
        return try await DurableFiles.withFileLock(store.opsPath) {
            try Task.checkCancellation()
            let currentState = try await store.replayedStateUnlocked(remember: false)
            guard currentState.items == state.items else { throw ChangedRead() }
            if !unmute && (!allowsAutomaticReminders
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
                    next.observed[handle] = facts[handle]?.observed
                }
                next.observed = next.observed.filter { facts[$0.key] != nil }
                next.ledger = next.ledger.filter { facts[$0.key] != nil }
                if proposal.openWindow { next = next.unmuted() }
                return (next, ())
            }.config
        }
    }

    public func recordNagDelivery(_ nag: DeskNotificationProposal.Nag, dataRoot: URL) async throws {
        guard let observed = facts[nag.handle]?.observed else { throw InvalidProposal() }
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

    private func notificationConsent(_ item: DeskItem) -> NotifyLevel? {
        if [.direct, .urgent].contains(item.notify.level) { return item.notify.level }
        guard item.notify.level == .quiet, item.notify.on.isEmpty,
              item.notify.cooldown?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return nil }
        var parent = item.parent
        var seen: Set<String> = [item.handle]
        while let handle = parent, seen.count <= deskMaxGraphDepth, seen.insert(handle).inserted {
            guard let ancestor = self.item(handle) else { return nil }
            if [.direct, .urgent].contains(ancestor.notify.level) {
                return ancestor.notify.isExplicitOnly ? nil : ancestor.notify.level
            }
            parent = ancestor.parent
        }
        return nil
    }

    private static func parking(_ item: DeskItem, now: Date, lookup: (String) -> DeskItem?) -> (parked: Bool, until: Date?) {
        var current: DeskItem? = item
        var seen: Set<String> = []
        var until: Date?
        while let row = current, seen.count < deskMaxGraphDepth, seen.insert(row.handle).inserted {
            if DeskSequencing.isDeferred(row, now: now) {
                guard let raw = row.deferUntil, let end = DeskSequencing.parseDeferStamp(raw), end > now else { return (true, nil) }
                until = max(until ?? end, end)
            }
            current = row.parent.flatMap(lookup)
        }
        if current != nil { return (true, nil) }
        return (until != nil, until)
    }
}
