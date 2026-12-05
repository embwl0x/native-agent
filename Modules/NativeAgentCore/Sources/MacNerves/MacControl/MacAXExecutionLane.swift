import CoreFoundation
import Dispatch
import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `MacAXExecutionLane.swift` | Dedicated Accessibility execution thread, run loop and result crossing |

/// AX IPC and observer delivery share one serial thread, independently of the app's windows.
/// Synchronous clients enter only from non-main execution; async surface entries must suspend their actor before calling.
enum MacAXExecutionLane {
    /// The lane thread's run loop, published once; CFRunLoop perform/wake calls are thread-safe.
    private static let lane: HeldHandle<CFRunLoop> = {
        let ready = DispatchSemaphore(value: 0)
        let published = Mutex<HeldHandle<CFRunLoop>?>(nil)
        let thread = Thread {
            published.withLock { $0 = HeldHandle(CFRunLoopGetCurrent()!) }
            // A port keeps the run loop alive even with no AX observers installed.
            let port = Port()
            RunLoop.current.add(port, forMode: .default)
            ready.signal()
            withExtendedLifetime(port) { CFRunLoopRun() }
        }
        thread.name = "com.nativeagent.mac-ax"
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()
        return published.withLock { $0! }
    }()

    /// One crossing of the lane: the borrowed closure in, the result out. The block clears the closure before it signals, so nothing
    /// holds the borrowed closure once the caller resumes, however long the run loop keeps the block itself.
    // CFRunLoopPerformBlock carries a borrowed synchronous closure and its unconstrained result until the semaphore signals.
    private final class Crossing<T>: @unchecked Sendable {
        var work: (() -> T)?
        var value: T?
    }

    static func sync<T>(_ body: () -> T) -> T {
        let loop = lane.value
        if CFEqual(CFRunLoopGetCurrent(), loop) { return body() }
        return withoutActuallyEscaping(body) { operation in
            let completed = DispatchSemaphore(value: 0)
            let crossing = Crossing<T>()
            crossing.work = operation
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
                autoreleasepool { crossing.value = crossing.work?() }
                crossing.work = nil
                completed.signal()
            }
            CFRunLoopWakeUp(loop)
            completed.wait()
            return crossing.value!
        }
    }

    /// Enqueue even on the lane so a burst of observer callbacks coalesces before its next tree read.
    static func async(_ body: @escaping @Sendable () -> Void) {
        let loop = lane.value
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { autoreleasepool(invoking: body) }
        CFRunLoopWakeUp(loop)
    }
}
