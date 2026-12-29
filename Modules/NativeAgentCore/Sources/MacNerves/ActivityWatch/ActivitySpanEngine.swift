import Foundation

// Blueprint: | `ActivitySpanEngine.swift` | `ActivitySpanEngine.process`: capture state transitions, policy gates, source title redaction and store commands |


public struct SystemActivityClock: Sendable {
    public init() {}

    public func wallNow() -> Double { Date().timeIntervalSince1970 }

    public func monotonicNow() -> Double {
        var timebase = mach_timebase_info_data_t()
        unsafe mach_timebase_info(&timebase)
        let ticks = mach_absolute_time()
        return Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000.0
    }
}


public enum ActivityInputEvent: Sendable, Equatable {
    case activate(pid: pid_t, bundleId: String, appName: String, at: Double)
    case appChange(at: Double)
    case focusEvent(at: Double)
    case titleChange(raw: String?, at: Double)
    case idle(at: Double)
    case lock(at: Double)
    case unlock(at: Double)
    case sleep(at: Double)
    case wake(at: Double)
    case terminate(at: Double)
    case observationUnavailable
    case heartbeat(at: Double)
}

public enum ActivityStoreCommand: Sendable, Equatable {
    case open(ActivitySpan)
    case touch(id: String, at: Double)
    case heartbeat(id: String, at: Double)
    case retitle(id: String, titleRedacted: String?, at: Double)
    case close(id: String, reason: ActivityCloseReason, at: Double)
    case reconcileAbandoned
}


public struct ActivitySpanEngine: Sendable {
    public struct OpenSpan: Sendable, Equatable {
        public let id: String
        public let pid: pid_t
        public let bundleId: String
        public let appName: String
        public var titleRedacted: String?
        public var titleSettled: Bool
        public let startedAt: Double
        public var lastSeenAt: Double
    }

    public private(set) var policy: ActivityPolicy
    public private(set) var openSpan: OpenSpan?
    public private(set) var isGated: Bool
    public private(set) var lastEmittedAt: Double

    private var titles = ActivityPolicy.TitleFilter()
    private var lockedByLock = false
    private var lockedBySleep = false
    public init(policy: ActivityPolicy) {
        self.policy = policy
        self.openSpan = nil
        self.isGated = false
        self.lastEmittedAt = 0
    }

    public mutating func updatePolicy(_ next: ActivityPolicy, at: Double) -> [ActivityStoreCommand] {
        policy = next
        titles = .init()
        guard let span = openSpan else { return [] }
        if !next.allowsCapture(bundleID: span.bundleId) {
            return [closeCurrent(reason: .appChange, at: at)].compactMap { $0 }
        }
        if span.titleRedacted != nil, !shouldReadTitle(bundleID: span.bundleId) {
            var commands: [ActivityStoreCommand] = []
            if let close = closeCurrent(reason: .windowChange, at: at) { commands.append(close) }
            commands.append(openNew(
                pid: span.pid, bundleId: span.bundleId, appName: span.appName,
                titleRedacted: nil, titleSettled: true, at: at
            ))
            return commands
        }
        return []
    }

    public func shouldCapture(bundleID: String) -> Bool {
        policy.allowsCapture(bundleID: bundleID)
    }

    mutating func shouldReadTitle(bundleID: String, under current: ActivityPolicy? = nil) -> Bool {
        titles.allows(bundleID, under: current ?? policy)
    }

    public func startupReconcile() -> [ActivityStoreCommand] {
        [.reconcileAbandoned]
    }


    public mutating func process(_ event: ActivityInputEvent) -> [ActivityStoreCommand] {
        switch event {
        case .activate(let pid, let bundleId, let appName, let at):
            return handleActivate(pid: pid, bundleId: bundleId, appName: appName, at: at)

        case .appChange(let at):
            return [closeCurrent(reason: .appChange, at: at)].compactMap { $0 }

        case .focusEvent(let at):
            return handleTouch(at: at)

        case .titleChange(let raw, let at):
            return handleTitleChange(raw: raw, at: at)

        case .idle(let at):
            return [closeCurrent(reason: .idle, at: at)].compactMap { $0 }

        case .lock(let at):
            lockedByLock = true
            isGated = true
            return [closeCurrent(reason: .lock, at: at)].compactMap { $0 }

        case .sleep(let at):
            lockedBySleep = true
            isGated = true
            return [closeCurrent(reason: .sleep, at: at)].compactMap { $0 }

        case .unlock(let at):
            lockedByLock = false
            isGated = lockedBySleep
            bump(at)
            return []

        case .wake(let at):
            lockedBySleep = false
            isGated = lockedByLock
            bump(at)
            return []

        case .terminate(let at):
            return [closeCurrent(reason: .quit, at: at)].compactMap { $0 }

        case .observationUnavailable:
            guard let span = openSpan else { return [] }
            return [closeCurrent(reason: .observationUnavailable, at: span.lastSeenAt)].compactMap { $0 }

        case .heartbeat(let at):
            guard !isGated, let span = openSpan else { return [] }
            let stamp = clamp(at)
            openSpan?.lastSeenAt = stamp
            return [.heartbeat(id: span.id, at: stamp)]
        }
    }

    private mutating func handleActivate(
        pid: pid_t, bundleId: String, appName: String, at: Double
    ) -> [ActivityStoreCommand] {
        guard !isGated else { return [] }

        guard policy.allowsCapture(bundleID: bundleId) else {
            return [closeCurrent(reason: .appChange, at: at)].compactMap { $0 }
        }

        titles = .init()
        if openSpan?.pid == pid {
            return handleTouch(at: at)
        }

        var commands: [ActivityStoreCommand] = []
        if let close = closeCurrent(reason: .appChange, at: at) { commands.append(close) }
        commands.append(openNew(
            pid: pid, bundleId: bundleId, appName: appName,
            titleRedacted: nil, titleSettled: false, at: at
        ))
        return commands
    }

    private mutating func handleTouch(at: Double) -> [ActivityStoreCommand] {
        guard !isGated, let span = openSpan else { return [] }
        let stamp = clamp(at)
        openSpan?.lastSeenAt = stamp
        return [.touch(id: span.id, at: stamp)]
    }

    private mutating func handleTitleChange(raw: String?, at: Double) -> [ActivityStoreCommand] {
        guard !isGated, let span = openSpan else { return [] }

        guard shouldReadTitle(bundleID: span.bundleId) else {
            return handleTouch(at: at)
        }

        let redacted = ActivityTitleRedaction.redact(raw)

        if !span.titleSettled {
            let stamp = clamp(at)
            openSpan?.titleRedacted = redacted
            openSpan?.titleSettled = true
            openSpan?.lastSeenAt = stamp
            return [.retitle(id: span.id, titleRedacted: redacted, at: stamp)]
        }

        guard redacted != span.titleRedacted else { return handleTouch(at: at) }

        var commands: [ActivityStoreCommand] = []
        if let close = closeCurrent(reason: .windowChange, at: at) { commands.append(close) }
        commands.append(openNew(
            pid: span.pid, bundleId: span.bundleId, appName: span.appName,
            titleRedacted: redacted, titleSettled: true, at: at
        ))
        return commands
    }


    private mutating func openNew(
        pid: pid_t, bundleId: String, appName: String, titleRedacted: String?,
        titleSettled: Bool, at: Double
    ) -> ActivityStoreCommand {
        let start = clamp(at)
        let span = ActivitySpan(
            id: UUID().uuidString,
            startedAt: start,
            endedAt: nil,
            lastSeenAt: start,
            bundleId: bundleId,
            appName: appName,
            titleRedacted: titleRedacted,
            eventCount: 0,
            closeReason: nil,
            tzOffsetMin: ActivitySpan.tzOffsetMinutes(at: Date(timeIntervalSince1970: start))
        )
        openSpan = OpenSpan(
            id: span.id,
            pid: pid,
            bundleId: bundleId,
            appName: appName,
            titleRedacted: titleRedacted,
            titleSettled: titleSettled,
            startedAt: start,
            lastSeenAt: start
        )
        return .open(span)
    }

    private mutating func closeCurrent(
        reason: ActivityCloseReason, at: Double
    ) -> ActivityStoreCommand? {
        guard let span = openSpan else { return nil }
        openSpan = nil
        let stamp = reason == .idle || reason == .observationUnavailable
            ? max(span.startedAt, at) : clamp(at)
        return .close(id: span.id, reason: reason, at: stamp)
    }

    private mutating func clamp(_ at: Double) -> Double {
        var stamp = max(at, lastEmittedAt)
        if let span = openSpan { stamp = max(stamp, span.lastSeenAt) }
        lastEmittedAt = stamp
        return stamp
    }

    private mutating func bump(_ at: Double) {
        lastEmittedAt = max(lastEmittedAt, at)
    }
}
