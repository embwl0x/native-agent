import CoreFoundation
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices

// Blueprint: | `MacAXEffectObservation.swift` | `MacAXEffectObserverSource`: Payload-free signals; bounded waits and lane-owned cleanup |


public struct MacAXEffectNotification: Sendable, Equatable {
    public let kind: String
    public let at: Date

    public init(kind: String, at: Date) {
        self.kind = kind
        self.at = at
    }
}

public protocol MacAXEffectObservation: AnyObject, Sendable {
    func stop()
}

public protocol MacAXEffectObserverSource: Sendable {
    func install(
        pid: Int32,
        kinds: [String],
        onNotification: @escaping @Sendable (MacAXEffectNotification) -> Void
    ) -> (any MacAXEffectObservation)?
}

public final class MacAXEffectCollector: Sendable {
    private struct State {
        var firstNotification: MacAXEffectNotification?
        var batch: [String: MacAXEffectNotification] = [:]
        var total = 0
        var seenKinds: Set<String> = []
        var pending = false
        var waiter: AsyncStream<Void>.Continuation?
    }
    private let state = Mutex(State())

    public init() {}

    public func record(_ notification: MacAXEffectNotification) {
        state.withLock { state in
            if state.total < Int.max { state.total += 1 }
            state.seenKinds.insert(notification.kind)
            state.batch[notification.kind] = notification
            if state.firstNotification == nil { state.firstNotification = notification }
            state.pending = true
            state.waiter?.yield(())
        }
    }

    func signal() {
        state.withLock { state in
            state.pending = true
            state.waiter?.yield(())
        }
    }

    func consumeSignal() -> Bool {
        return state.withLock { state in
            let fired = state.pending
            state.pending = false
            return fired
        }
    }

    func waitForSignal(seconds: Double) async -> Bool {
        let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        state.withLock { state in
            state.waiter = continuation
            if state.pending { continuation.yield(()) }
        }
        defer { finishWaiting() }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in events { break }
            }
            group.addTask {
                do { try await Task.sleep(for: .seconds(max(0, seconds))) }
                catch { return }
            }
            await group.next()
            group.cancelAll()
        }
        return consumeSignal()
    }

    func finishWaiting() {
        let live = state.withLock { state in
            defer { state.waiter = nil }
            return state.waiter
        }
        live?.finish()
    }

    func drain() -> [MacAXEffectNotification] {
        state.withLock { state in
            let result = Array(state.batch.values).sorted { $0.at < $1.at }
            state.batch.removeAll(keepingCapacity: true)
            state.pending = false
            return result
        }
    }

    func saw(_ kind: String) -> Bool { state.withLock { $0.seenKinds.contains(kind) } }

    func effectWait(startedAt: Date) -> MacActClosedLoop.EffectWait {
        state.withLock { state in
            MacActClosedLoop.EffectWait(observed: state.total > 0,
                firstNotificationMs: state.firstNotification.map { max(0, Int($0.at.timeIntervalSince(startedAt) * 1000)) },
                notifications: state.seenKinds.sorted(), notificationCount: state.total)
        }
    }

    public func first() -> MacAXEffectNotification? {
        state.withLock { $0.firstNotification }
    }
}



private final class MacAXEffectObserverBox {
    let onNotification: @Sendable (MacAXEffectNotification) -> Void
    init(onNotification: @escaping @Sendable (MacAXEffectNotification) -> Void) {
        self.onNotification = onNotification
    }
}

@safe private final class SystemMacAXEffectObservation: MacAXEffectObservation, @unchecked Sendable {
    private let stopped = Atomic(false)
    private let observer: AXObserver
    private let element: AXUIElement
    private let kinds: [String]
    private let refcon: UnsafeMutableRawPointer

    init(observer: AXObserver, element: AXUIElement, kinds: [String], refcon: UnsafeMutableRawPointer) {
        self.observer = observer
        self.element = element
        self.kinds = kinds
        unsafe self.refcon = refcon
    }

    func stop() {
        guard !stopped.exchange(true, ordering: .acquiringAndReleasing) else { return }
        MacAXExecutionLane.sync {
            for kind in kinds {
                AXObserverRemoveNotification(observer, element, kind as CFString)
            }
            CFRunLoopRemoveSource(
                CFRunLoopGetCurrent(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
        }
        unsafe Unmanaged<MacAXEffectObserverBox>.fromOpaque(refcon).release()
    }

    deinit { stop() }
}

public struct SystemMacAXEffectObserverSource: MacAXEffectObserverSource {
    public init() {}

    public func install(
        pid: Int32,
        kinds: [String],
        onNotification: @escaping @Sendable (MacAXEffectNotification) -> Void
    ) -> (any MacAXEffectObservation)? {
        MacAXExecutionLane.sync {
            var observer: AXObserver?
            let callback: AXObserverCallback = { _, element, notification, refcon in
                guard let refcon = unsafe refcon else { return }
                let box = unsafe Unmanaged<MacAXEffectObserverBox>.fromOpaque(refcon).takeUnretainedValue()
                let kind = notification as String
                if kind == kAXSheetCreatedNotification { MacBodyNerve.shared.sheetCreated(element) }
                box.onNotification(MacAXEffectNotification(kind: kind, at: Date()))
            }
            guard unsafe AXObserverCreate(pid, callback, &observer) == .success, let observer else {
                return nil
            }
            let box = MacAXEffectObserverBox(onNotification: onNotification)
            let refcon = unsafe Unmanaged.passRetained(box).toOpaque()
            let element = AXUIElementCreateApplication(pid)
            var subscribed: [String] = []
            for kind in kinds {
                if unsafe AXObserverAddNotification(observer, element, kind as CFString, refcon) == .success {
                    subscribed.append(kind)
                }
            }
            guard !subscribed.isEmpty else {
                unsafe Unmanaged<MacAXEffectObserverBox>.fromOpaque(refcon).release()
                return nil
            }
            CFRunLoopAddSource(
                CFRunLoopGetCurrent(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
            return unsafe SystemMacAXEffectObservation(
                observer: observer,
                element: element,
                kinds: subscribed,
                refcon: refcon
            )
        }
    }
}


public func defaultMacAXEffectObserverSource() -> any MacAXEffectObserverSource {
    return SystemMacAXEffectObserverSource()
}
