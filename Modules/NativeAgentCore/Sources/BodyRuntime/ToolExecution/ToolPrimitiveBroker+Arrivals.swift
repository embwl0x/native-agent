import SenseCore
import Foundation
import PersistenceCore
import Network
import NativeAgentShared
// Blueprint: | `ToolPrimitiveBroker+Arrivals.swift` | Held input and waiters |

extension ToolPrimitiveBroker {
    func receive(_ args: [String: JSONValue], buffered: Bool, onActivity: (@Sendable () -> Void)?) async throws -> JSONValue {
        let id = try text(args, "id")
        guard connections[id] != nil else { throw Self.inputFailure("invalid_handle", field: "id",
            accepted: "a live network.connect or network.accept id from this ability", detail: "This ability does not own that connection.") }
        while true {
            guard let arrival = try await next(id, buffered: buffered, onActivity: onActivity) else { return Self.noOutput }
            switch arrival {
            case .bytes(let data, _, let end):
                if var piece = piece(id, data, end: end) {
                    piece["eof"] = .bool(end)
                    return bufferedReply(piece, id: id)
                }
                if end { return bufferedReply(["text": .string(""), "eof": .bool(true)], id: id) }
            case .failed(let error): throw error
            default: throw CancellationError()
            }
        }
    }

    func piece(_ key: String, _ data: Data, end: Bool) -> [String: JSONValue]? {
        let data = streams[key, default: SecretStream()].characters(data, end: end, redactor)
        if data.isEmpty { return nil }
        if let text = String(data: data, encoding: .utf8) { return ["text": .string(text)] }
        return ["base64": .string(data.base64EncodedString()), "binary": .bool(true)]
    }


    static var noOutput: JSONValue { .object(["eof": .bool(false), "pending": .bool(false)]) }

    func bufferedReply(_ fields: [String: JSONValue], id: String) -> JSONValue {
        var reply = fields
        if held != nil { reply["pending"] = .bool(inbox[id]?.isEmpty == false) }
        return .object(reply)
    }

    func arrive(_ id: String, _ arrival: Arrival) {
        guard !closed, connections[id] != nil || programs[id] != nil || listeners[id] != nil else { return }
        if case .failed = arrival { programs[id]?.end() }
        if case .exit = arrival { programs[id]?.closeInput() }
        if let waiting = readers.removeValue(forKey: id) { return complete(waiting.read, .success(arrival)) }
        inbox[id, default: []].append(arrival)
        announce(id)
    }

    func announce(_ id: String) {
        let kind = programs[id] != nil ? "program" : listeners[id] != nil ? "listener" : "connection"
        held?.signal("held", part: abilityID, ["id": .string(id), "kind": .string(kind)])
    }

    func hasBufferedOutput(_ id: String) -> Bool {
        var consumed = 0
        for arrival in inbox[id] ?? [] {
            guard case .bytes(let data, let stream, false) = arrival else { break }
            let key = id + (stream ?? "")
            var decoder = streams[key] ?? SecretStream()
            guard decoder.characters(data, end: false, redactor).isEmpty else { break }
            streams[key] = decoder
            programs[id]?.backlog.read(data.count)
            consumed += 1
        }
        if consumed > 0 { inbox[id]?.removeFirst(consumed); pump(id) }
        return inbox[id]?.isEmpty == false
    }

    func next(_ id: String, buffered: Bool, onActivity: (@Sendable () -> Void)?) async throws -> Arrival? {
        try Task.checkCancellation()
        guard !closed, programs[id] != nil || connections[id] != nil || listeners[id] != nil else { throw CancellationError() }
        let arrival: Arrival
        if let first = inbox[id]?.first {
            inbox[id]?.removeFirst()
            arrival = first
        } else if let end = ended[id] { return end }
        else {
            if buffered { return nil }
            guard readers[id] == nil else { throw SenseFailure(code: "busy", message: "Another read of \(id) is already waiting.") }
            pump(id)
            reads += 1
            let token = reads
            if closed || Task.isCancelled { throw CancellationError() }
            let read = Read()
            readers[id] = (token, read)
            await read.done.park()
            endRead(id, token, CancellationError())
            guard let result = read.result else {
                throw SenseFailure(code: "read_unsettled", message: "The stream reader woke without its result.")
            }
            arrival = try result.get()
            guard !closed, programs[id] != nil || connections[id] != nil || listeners[id] != nil else { throw CancellationError() }
        }
        if held != nil { drained.insert(id) }
        onActivity?()
        if case .bytes(_, let stream, true) = arrival { ended[id] = .bytes(Data(), stream: stream, eof: true) }
        else if arrival.ends { ended[id] = arrival } else { pump(id) }
        return arrival
    }

    private func endRead(_ id: String, _ token: Int, _ error: Error) {
        guard readers[id]?.token == token, let waiting = readers.removeValue(forKey: id) else { return }
        complete(waiting.read, .failure(error))
    }

    /// Keep one read outstanding only while no connection piece waits unread, bounding held input.
    func pump(_ id: String) {
        guard let connection = connections[id], !pumping.contains(id), ended[id] == nil, inbox[id]?.isEmpty ?? true else { return }
        pumping.insert(id)
        Task.detached { await self.pumped(id, connection) }
    }

    private func pumped(_ id: String, _ connection: NWConnection) async {
        let arrival: Arrival
        do { arrival = try await receive(connection, onActivity: nil) } catch { arrival = .failed(error) }
        pumping.remove(id)
        arrive(id, arrival)
    }

    func receive(_ connection: NWConnection, maximum: Int = ToolPrimitiveBroker.byteLimit,
                         onActivity: (@Sendable () -> Void)?) async throws -> Arrival {
        try await networkReply(onActivity: onActivity, cancel: { connection.cancel() }) { (done: AsyncThrowingStream<Arrival, Error>.Continuation) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maximum) { data, _, complete, error in
                if let error { done.finish(throwing: error) } else { done.yield(.bytes(data ?? Data(), stream: nil, eof: complete)); done.finish() }
            }
        }
    }

    func forget(_ id: String) {
        inbox[id] = nil; ended[id] = nil; pumping.remove(id)
        drained.remove(id)
        for key in [id, id + "stdout", id + "stderr"] { streams[key] = nil }
        if let waiting = readers.removeValue(forKey: id) { complete(waiting.read, .failure(CancellationError())) }
    }
}
