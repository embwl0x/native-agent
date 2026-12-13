import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import CoreGraphics
import AppKit
import NativeAgentShared
import UserNotifications
import SenseCore
import Synchronization
// Blueprint: | `MacActSerial.swift` | `MacActSerial`: FIFO acts/watch hands; release held input on transfer and pass raced slots |

actor MacActSerial {
    static let shared = MacActSerial()
    private var busy = false
    private var waiters: [(UUID, ScopedWaiter)] = []
    private weak var inputOwner: MacDriverBinding?
    private weak var foregroundOwner: MacForegroundPart?

    func claimForeground(for part: MacForegroundPart?) -> Bool {
        if let owner = foregroundOwner, owner !== part, owner.state.withLock({ $0.lease != nil }) { return false }
        foregroundOwner = part
        return true
    }

    func ownInputs(_ binding: MacDriverBinding?) {
        if inputOwner !== binding { inputOwner?.releaseHeldInputs() }
        inputOwner = binding
    }

    func holding<Value: Sendable, Failure: Error>(
        context: MacOperationContext, _ work: @Sendable (MacOperationContext) async throws(Failure) -> Value
    ) async throws(Failure) -> Value? {
        guard await acquire(context: context) else { return nil }
        let outcome: Result<Value, Failure>
        do { outcome = .success(try await work(context.with(\.holdsActSerial, true))) }
        catch { outcome = .failure(error) }
        await settle { await self.release() }
        return try outcome.get()
    }

    func acquire(context: MacOperationContext) async -> Bool {
        guard !Task.isCancelled, !context.expired else { return false }
        guard busy else { busy = true; return true }
        let id = UUID()
        let done = ScopedWaiter()
        waiters.append((id, done))
        await done.park(budget: context.waitBudget)
        if let index = waiters.firstIndex(where: { $0.0 == id }) {
            waiters.remove(at: index)
            return false
        }
        if Task.isCancelled || context.expired { release(); return false }
        return true
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().1.resume() }
    }
}
