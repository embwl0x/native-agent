import UIKit
// Blueprint: | `BackgroundTime.swift` | Time to finish what the user started after they lock the phone or leave the app |

@MainActor
final class BackgroundTime {
    private var task: UIBackgroundTaskIdentifier = .invalid

    private init(_ name: String) {
        task = UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: Self.expired(self))
    }

    @discardableResult
    static func hold<Result>(_ name: String, _ work: @MainActor () async throws -> Result) async rethrows -> Result {
        let time = BackgroundTime(name)
        defer { time.end() }
        return try await work()
    }

    private nonisolated static func expired(_ owner: BackgroundTime) -> @Sendable () -> Void {
        { [weak owner] in Task { @MainActor in owner?.end() } }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
