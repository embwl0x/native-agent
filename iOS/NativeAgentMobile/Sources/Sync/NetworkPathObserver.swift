import Dispatch
import Foundation
import Observation
import Network
// Blueprint: | `NetworkPathObserver.swift` | Phone network path reachability and change publication |

@MainActor
@Observable
final class NetworkPathObserver {
    static let shared = NetworkPathObserver()

    private(set) var isOffline: Bool?

    private let monitor: NWPathMonitor
    private let queue = DispatchQueue(label: "io.nativeagent.mobile.networkpath")
    @ObservationIgnored private var started = false

    init(monitor: NWPathMonitor = NWPathMonitor()) {
        self.monitor = monitor
    }

    private struct Connected: NotificationCenter.MainActorMessage {
        typealias Subject = NetworkPathObserver
        let restored: Bool
    }

    func onConnection(_ action: @escaping @MainActor (Bool) -> Void) -> NotificationCenter.ObservationToken {
        let token = NotificationCenter.default.addObserver(of: self, for: Connected.self) { action($0.restored) }
        start()
        if isOffline == false { Task { action(false) } }
        return token
    }

    private func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.isOffline != offline else { return }
                let restored = self.isOffline == true
                self.isOffline = offline
                if !offline { NotificationCenter.default.post(Connected(restored: restored), subject: self) }
            }
        }
        monitor.start(queue: queue)
    }
}
