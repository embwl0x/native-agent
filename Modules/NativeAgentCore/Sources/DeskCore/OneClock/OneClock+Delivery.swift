import Synchronization
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `OneClock+Delivery.swift` | Offer owed occurrences by attachment, order deliveries and hand remaining debt to a new handler |

extension OneClock {
    struct Offer: Hashable {
        let owner: String
        let id: String
        let stamp: String?
        let instant: Date

        init(_ time: Time, _ instant: Date) {
            owner = time.owner
            id = time.id
            stamp = time.declarationStamp
            self.instant = instant
        }
    }

    func offer(_ times: [String: Time]) {
        for time in times.values { offer(time) }
    }

    private func offer(_ time: Time) {
        guard deliveries != nil, !withdrawingIDs.contains(time.id),
              let owed = time.owed, let handler = handlers[time.owner] else { return }
        for instant in owed {
            let key = Offer(time, instant)
            if let previous = offers[key] {
                if previous.attachment != handler.id { return }
                continue
            }
            let task = time.isSourceDriven
                ? enqueueSource(time, wake: "clock", handler: handler, owed: instant)
                : enqueueOwed(time, instant, handler: handler)
            offers[key] = (handler.id, task)
        }
    }

    private func retire(_ time: Time, _ instant: Date) {
        guard let old = offers.removeValue(forKey: Offer(time, instant)),
              let handler = handlers[time.owner], handler.id != old.attachment,
              let current = loaded?[time.id], current.sharesDeliveryHistory(with: time) else { return }
        offer(current)
    }

    static func tailKey(_ time: Time) -> String? {
        time.declarationStamp.map { time.id + "#" + $0 }
    }

    private func tail(_ time: Time, token: UUID, _ task: Task<Void, Never>) {
        if let key = Self.tailKey(time) { owedTails[key] = (token, task) }
    }

    private func untail(_ time: Time, token: UUID) {
        if let key = Self.tailKey(time), owedTails[key]?.token == token { owedTails[key] = nil }
    }

    private func enqueueOwed(_ time: Time, _ instant: Date, handler: Handler) -> Task<Void, Never> {
        let id = time.id, stamp = time.declarationStamp
        let previous = Self.tailKey(time).flatMap { owedTails[$0]?.task }
        let token = UUID()
        let task = Task {
            await previous?.value
            if !Task.isCancelled, let current = try? read()[id], current.declarationStamp == stamp,
               current.owed?.contains(instant) == true {
                do {
                    try await handler.deliver(current, instant)
                    accepted(current, instant)
                } catch {
                    unaccepted(current, instant, error)
                }
            }
            untail(time, token: token)
            retire(time, instant)
        }
        tail(time, token: token, task)
        return task
    }

    private func unaccepted(_ time: Time, _ instant: Date, _ error: any Error) {
        guard !(error is CancellationError) else { return }
        ModuleLog.app("[clock] %@ at %@ stays owed: %@", time.id, NativeTimestampFormat.fractionalUTCOffset(instant), error.localizedDescription)
    }

    private func accepted(_ delivered: Time, _ instant: Date) {
        let id = delivered.id
        do {
            var times = try read()
            guard var time = times[id], time.declarationStamp == delivered.declarationStamp,
                  let owed = time.owed, owed.contains(instant) else { return }
            time.accept(instant)
            times[id] = time
            try save(times)
        } catch {
            ModuleLog.app("[clock] could not record that %@'s owner took its occurrence; it stays owed: %@", id, error.localizedDescription)
        }
    }

    public func deliverNow(_ id: String) async throws -> Bool {
        try await deliverNow(id, when: { _ in true })
    }

    func deliverSource(_ id: String, signalledAt: ContinuousClock.Instant) async throws {
        _ = try await deliverNow(id, signalledAt: signalledAt, when: { $0.isSourceDriven })
    }

    func deliverNow(_ id: String, signalledAt: ContinuousClock.Instant? = nil,
                    when eligible: @escaping @Sendable (Time) -> Bool) async throws -> Bool {
        guard !Task.isCancelled, deliveries != nil, let time = try read()[id], time.isPending, eligible(time),
              let handler = handlers[time.owner] else { return false }
        guard time.isSourceDriven else {
            guard Self.tailKey(time) != nil else {
                try await handler.deliver(time, Date())
                return true
            }
            guard !withdrawingIDs.contains(id) else { return false }
            let previous = Self.tailKey(time).flatMap { owedTails[$0]?.task }
            let token = UUID()
            let run = Task { () -> Result<Bool, any Error> in
                await previous?.value
                let outcome: Result<Bool, any Error>
                if Task.isCancelled {
                    outcome = .failure(CancellationError())
                } else if let current = try? read()[id], current.isPending, current.declarationStamp == time.declarationStamp {
                    do { try await handler.deliver(current, Date()); outcome = .success(true) } catch { outcome = .failure(error) }
                } else {
                    outcome = .success(false)
                }
                untail(time, token: token)
                return outcome
            }
            tail(time, token: token, Task { _ = await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() } })
            let outcome = await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() }
            return try outcome.get()
        }
        if withdrawingIDs.contains(id) { droppedSignals[id] = signalledAt ?? .now }
        guard !withdrawingIDs.contains(id),
              signalledAt.map({ $0 >= max(handler.attached, time.sourceDeclaredAt ?? handler.attached) }) ?? true else { return false }
        let wake = signalledAt.map { $0 > handler.attached } == true ? "change" : nil
        await enqueueSource(time, wake: wake, handler: handler).value
        return true
    }

    static func fireEvidence(at: Date, wake: String) -> JSONValue {
        .object(["at": .string(NativeTimestampFormat.fractionalUTCOffset(at)), "wake": .string(wake)])
    }

    private func enqueueSource(_ time: Time, wake: String?, handler: Handler, owed: Date? = nil) -> Task<Void, Never> {
        let id = time.id
        let made = time.payload?.objectValue?["made"]
        let previous = sourceTails[id].flatMap { deliveries?[$0] }
        let deliveryID = UUID()
        let task = Task {
            await withTaskCancellationHandler {
                if let previous { await previous.value }
            } onCancel: {
                previous?.cancel()
            }
            var outcome: Result<Void, any Error> = .failure(CancellationError())
            if !Task.isCancelled, var times = loaded, var current = times[id], current.isPending, current.isSourceDriven,
               current.payload?.objectValue?["made"] == made, handlers[current.owner]?.id == handler.id {
                let at = Date()
                if let wake {
                    current.lastSourceFire = Self.fireEvidence(at: at, wake: wake)
                    times[id] = current
                    do { try save(times) }
                    catch {
                        ModuleLog.app("[clock] could not record watch fire %@: %@", id, error.localizedDescription)
                    }
                }
                do { try await handler.deliver(current, owed ?? at); outcome = .success(()) }
                catch { outcome = .failure(error) }
            } else if !Task.isCancelled, let times = loaded,
                      times[id].map({ !$0.isPending || !$0.isSourceDriven || $0.payload?.objectValue?["made"] != made }) ?? true {
                outcome = .success(())
            }
            if let owed {
                switch outcome {
                case .success: accepted(time, owed)
                case .failure(let error): unaccepted(time, owed, error)
                }
            }
            if sourceTails[id] == deliveryID { sourceTails[id] = nil }
            delivered(deliveryID)
            if let owed { retire(time, owed) }
        }
        sourceTails[id] = deliveryID
        deliveries?[deliveryID] = task
        return task
    }
}
