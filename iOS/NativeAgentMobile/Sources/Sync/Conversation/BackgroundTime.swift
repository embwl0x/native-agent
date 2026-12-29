import Synchronization
import UIKit
// Blueprint: | `BackgroundTime.swift` | A single grant of background time, released by completion or inline at expiry, including short local writes off main |

final class BackgroundTime: Sendable {
    private let application: UIApplication
    private let task = Mutex<UIBackgroundTaskIdentifier?>(nil)

    init(_ name: String, application: UIApplication, expired: @escaping @MainActor @Sendable () -> Void = {}) {
        self.application = application
        let id = application.beginBackgroundTask(withName: name) { [weak self] in
            if self?.end() == true { expired() }
        }
        let spent = task.withLock { current in
            guard current == nil else { return true }
            current = id
            return false
        }
        if spent, id != .invalid { application.endBackgroundTask(id) }
    }

    var active: Bool { task.withLock { $0 != .invalid } }

    static func writing(_ application: UIApplication) throws -> @Sendable () -> Void {
        let time = BackgroundTime("NativeAgent conversation", application: application)
        guard time.active else { throw CancellationError() }
        return { time.end() }
    }

    @MainActor @discardableResult
    static func hold<Result>(_ name: String, _ work: @MainActor () async throws -> Result) async rethrows -> Result {
        let time = BackgroundTime(name, application: .shared)
        defer { time.end() }
        return try await work()
    }

    @discardableResult
    func end() -> Bool {
        let id = task.withLock { current in
            defer { current = .invalid }
            return current
        }
        guard id != .invalid else { return false }
        if let id { application.endBackgroundTask(id) }
        return true
    }
}
