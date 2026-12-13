import CoreFoundation
import Dispatch
import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `MacAXExecutionLane.swift` | Dedicated Accessibility execution thread, run loop and result crossing |

enum MacAXExecutionLane {
    private static let lane: HeldHandle<CFRunLoop> = {
        let ready = DispatchSemaphore(value: 0)
        let published = Mutex<HeldHandle<CFRunLoop>?>(nil)
        let thread = Thread {
            published.withLock { $0 = HeldHandle(CFRunLoopGetCurrent()!) }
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

    static func async(_ body: @escaping @Sendable () -> Void) {
        let loop = lane.value
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { autoreleasepool(invoking: body) }
        CFRunLoopWakeUp(loop)
    }
}
