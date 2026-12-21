import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `ProviderWire.swift` | Provider HTTP byte transfer, request receipts and response lifetime |

public struct ProviderHTTPBytes: AsyncSequence, Sendable {
    public typealias Element = UInt8
    public let task: URLSessionDataTask
    private let chunks: AsyncThrowingStream<Data, Error>
    private let completeTransfer: @Sendable () -> Void
    private let cancelTransfer: @Sendable () -> Void

    fileprivate init(task: URLSessionDataTask, chunks: AsyncThrowingStream<Data, Error>,
                     complete: @escaping @Sendable () -> Void, cancel: @escaping @Sendable () -> Void) {
        self.task = task
        self.chunks = chunks
        completeTransfer = complete
        cancelTransfer = cancel
    }

    public func complete() { completeTransfer() }
    public func cancel() { cancelTransfer() }

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(chunks: chunks.makeAsyncIterator()) }

    public struct AsyncIterator: AsyncIteratorProtocol {
        fileprivate var chunks: AsyncThrowingStream<Data, Error>.Iterator
        private var chunk: Data.Iterator?

        fileprivate init(chunks: AsyncThrowingStream<Data, Error>.Iterator) { self.chunks = chunks }

        public mutating func next() async throws -> UInt8? {
            try Task.checkCancellation()
            while true {
                if let byte = chunk?.next() { return byte }
                guard let data = try await chunks.next(isolation: #isolation) else { return nil }
                chunk = data.makeIterator()
            }
        }
    }
}

private final class ProviderHTTPTransfer: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var header: CheckedContinuation<URLResponse, Error>?
        var response: Result<URLResponse, Error>?
        var finished = false
        var observedFirstBodyBytes = false
        var task: URLSessionDataTask?
        var path: Task<Void, Never>?
        var redirected = false
    }
    private let state: Mutex<State>
    private let body: AsyncThrowingStream<Data, Error>.Continuation
    private let call: LLMCall
    private let requestID: String
    private let life: (watch: TurnDeadline, id: UUID)?

    init(task: URLSessionDataTask, body: AsyncThrowingStream<Data, Error>.Continuation, call: LLMCall, requestID: String, what: String) {
        state = Mutex(State(task: task))
        self.body = body
        self.call = call
        self.requestID = requestID
        life = call.turn?.enclosingCall.map { ($0, $0.attach(.request(task, what: what))) }
    }

    private func observeNetworkPath() {
        let paths = NetworkSense.changes
        let observer = Task { [weak self] in
            for await up in paths {
                if Task.isCancelled { return }
                if !up {
                    self?.finish(error: ProviderFailure.Diagnostic(cause: .offline,
                        detail: "This Mac's network path became unsatisfied while the model request was open."), cancel: true)
                    return
                }
            }
        }
        let ended = state.withLock {
            if $0.finished { return true }
            $0.path = observer
            return false
        }
        if ended { observer.cancel() }
    }

    func open(requiresNetworkPath: Bool) async throws -> URLResponse {
        if requiresNetworkPath { observeNetworkPath() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready = state.withLock { state -> Result<URLResponse, Error>? in
                    if let response = state.response { return response }
                    state.header = continuation
                    if let task = state.task {
                        task.resume()
                        call.lifetime.transportDispatched?()
                    }
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: {
            self.finish(error: CancellationError(), cancel: true)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let accepted = state.withLock { state -> Bool in
            guard !state.finished else { return false }
            state.response = .success(response)
            var fields: [String: JSONValue] = [:]
            if let http = response as? HTTPURLResponse { fields["statusCode"] = .int(Int64(http.statusCode)) }
            trace(kind: "provider.httpHeadersOpened", fields: fields)
            state.header?.resume(returning: response)
            state.header = nil
            return true
        }
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        life?.watch.moved()
        state.withLock {
            guard !$0.finished else { return }
            if !$0.observedFirstBodyBytes, !data.isEmpty {
                $0.observedFirstBodyBytes = true
                trace(kind: "provider.httpFirstBodyBytes", fields: ["bodyChunkBytes": .int(Int64(data.count))])
            }
            body.yield(data)
        }
    }

    private func trace(kind: String, fields: [String: JSONValue]) {
        var payload = fields
        payload["request"] = .string(requestID)
        payload["conversationRequest"] = .bool(call.conversationRequest)
        if let admission = call.admission {
            payload["provider"] = .string(admission.provider)
            payload["model"] = .string(admission.model)
            if let effort = admission.reasoningEffort { payload["reasoningEffort"] = .string(effort) }
        }
        TurnTraceBus.fireFromContext(kind: kind, surface: call.surface, payload: .object(payload), turn: call.turn)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        state.withLock { $0.redirected = true }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let answered = state.withLock { $0.redirected }
        finish(error: answered && error.map(ProviderFailure.unreached) == true
            ? ProviderFailure.Diagnostic(cause: .network, detail: ProviderFailure.diagnosticDescription(error!)) : error, cancel: false)
    }

    func finish(error: Error?, cancel: Bool) {
        let owned = state.withLock { state -> (URLSessionDataTask?, Task<Void, Never>?, Error?)? in
            guard !state.finished else { return nil }
            state.finished = true
            var terminal = error
            if state.response == nil {
                let missing = error ?? ProviderFailure.Diagnostic(cause: .malformedResponse,
                    detail: "The provider's HTTP task completed without response headers.")
                terminal = missing
                state.response = .failure(missing)
                state.header?.resume(throwing: missing)
                state.header = nil
            }
            let owned = (state.task, state.path, terminal)
            state.task = nil
            state.path = nil
            return owned
        }
        guard let owned else { return }
        if let life { life.watch.detach(life.id) }
        owned.1?.cancel()
        if cancel { owned.0?.cancel() }
        if let error = owned.2 { body.finish(throwing: error) }
        else { body.finish() }
        let status = owned.2 == nil ? "completed" : (owned.2 is CancellationError ? "cancelled" : "failed")
        var payload: [String: JSONValue] = ["request": .string(requestID), "status": .string(status)]
        if let error = owned.2 { payload["cause"] = .string(ProviderFailure.diagnosticDescription(error)) }
        TurnTraceBus.fireFromContext(kind: "provider.httpRequestEnded", surface: call.surface, payload: .object(payload), turn: call.turn)
    }
}

public enum ProviderWire {
    public static func open(_ session: URLSession, _ request: URLRequest, call: LLMCall, authorize: (@Sendable () throws -> Void)? = nil) async throws
        -> (ProviderHTTPBytes, URLResponse) {
        let requiresNetworkPath = !["localhost", "127.0.0.1", "::1", "[::1]"].contains(request.url?.host?.lowercased() ?? "")
        if requiresNetworkPath {
            await waiting(on: "network path", detail: "Waiting for this Mac's network", call: call)
            try await NetworkSense.returns()
        }
        try Task.checkCancellation()
        var request = request
        request.timeoutInterval = .infinity
        let label = call.admission.map { ProviderRouter.displayName(for: $0.provider) } ?? request.url?.host ?? "provider"
        await waiting(on: "provider response", detail: "Waiting on \(label)", call: call)
        try Task.checkCancellation()
        try authorize?()
        let requestID = UUID().uuidString.lowercased()
        let pair = AsyncThrowingStream<Data, Error>.makeStream()
        let task = session.dataTask(with: request)
        let transfer = ProviderHTTPTransfer(task: task, body: pair.continuation, call: call, requestID: requestID, what: "\(label)'s answer")
        task.delegate = transfer
        pair.continuation.onTermination = { [weak transfer] ending in
            if case .cancelled = ending { transfer?.finish(error: CancellationError(), cancel: true) }
        }
        call.lifetime.sending?()
        TurnTraceBus.fireFromContext(kind: "provider.httpRequestStarted", surface: call.surface,
            payload: .object(["request": .string(requestID), "requestBodyBytes": .int(Int64(request.httpBody?.count ?? 0))]), turn: call.turn)
        call.sentCredential?.sending(request)
        let response = try await transfer.open(requiresNetworkPath: requiresNetworkPath)
        call.lifetime.response?(response)
        call.lifetime.activity?()
        return (ProviderHTTPBytes(task: task, chunks: pair.stream, complete: {
            transfer.finish(error: nil, cancel: true)
        }, cancel: {
            transfer.finish(error: CancellationError(), cancel: true)
        }), response)
    }

    static func waiting(on reason: String, detail: String, call: LLMCall) async {
        let since = Date()
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        await status(kind: "provider.waiting", detail: "\(detail) since \(clock.string(from: since))",
            facts: ["on": .string(reason), "since": .string(ISO8601DateFormatter().string(from: since))], call: call)
    }

    static func status(kind: String, detail: String, facts: [String: JSONValue], call: LLMCall) async {
        var payload = facts
        payload["detail"] = .string(detail)
        payload["cancel"] = .string("Stop")
        TurnTraceBus.fireFromContext(kind: kind, surface: call.surface, payload: .object(payload), turn: call.turn)
        await call.lifetime.status?(kind, detail)
    }


}
