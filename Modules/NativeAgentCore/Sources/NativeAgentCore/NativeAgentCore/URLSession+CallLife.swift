import Foundation
import Synchronization
// Blueprint: | `URLSession+CallLife.swift` | Attach request tasks and byte progress to a call watch |

extension URLSession {
    public func data(for request: URLRequest, life: TurnDeadline?) async throws -> (Data, URLResponse) {
        guard let life else { return try await data(for: request) }
        let owner = RequestLife(watch: life, what: request.url?.host.map { "the request to \($0)" } ?? "the request")
        defer { owner.detach() }
        return try await data(for: request, delegate: owner)
    }
}

/// Attaches a request's task to the waiting call's watch once URLSession creates it, and reports sent bytes as life.
private final class RequestLife: NSObject, URLSessionTaskDelegate, Sendable {
    private let watch: TurnDeadline
    private let what: String
    private let state = Mutex((attached: Optional<UUID>.none, ended: false))

    init(watch: TurnDeadline, what: String) { self.watch = watch; self.what = what }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        state.withLock { if !$0.ended { $0.attached = watch.attach(.request(task, what: what)) } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) { watch.moved() }

    func detach() { state.withLock { $0.ended = true; if let attached = $0.attached { watch.detach(attached) } } }
}
