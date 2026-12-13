import CoreFoundation
import Darwin
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import Network
import ProviderRouting
import CFNetwork
import MacNerves
// Blueprint: | `ToolPrimitiveBroker+Fetch.swift` | Fetch transport and receipts |

extension ToolPrimitiveBroker {
    func sendFetch(_ args: [String: JSONValue], to destination: URL, execution: OwnedProgramExecution) async throws -> JSONValue {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let token = UUID(), reply = ContinuationOnce<Result<JSONValue, Error>>()
        let id = "fetch:" + token.uuidString.lowercased()
        let keepsRecord = AuthoredToolEffects.fetchEffect(args).keepsRecord
        if keepsRecord { beginFetchRecord(id, execution: execution) }
        let transport = Task.detached {
            let outcome: Result<JSONValue, Error>
            do { outcome = .success(try await self.fetch(args, to: destination, onActivity: execution.onActivity)) }
            catch { outcome = .failure(error) }
            let settled = await settle { await self.settleFetch(outcome, id: id, keepsRecord: keepsRecord, sealed: args["keep"] != nil) }
            reply.resume(settled)
            await self.finishedFetch(token)
        }
        fetches[token] = transport
        return try await reply.wait(cancellingWith: .failure(CancellationError())).get()
    }

    private func finishedFetch(_ token: UUID) { fetches[token] = nil }

    func beginFetchRecord(_ id: String, execution: OwnedProgramExecution) {
        let cause = execution.turn.map { [$0.id] } ?? [], part = abilityID
        ExperienceStore.record(dataRoot, id, [.begin(Experience(id: id, kind: .act, cause: cause,
            face: .init(words: "Fetch for ability \(part) is awaiting its transport outcome.", artifacts: []),
            owes: ["finish": .init(to: "self")],
            claims: RepairDebt(owner: "ability " + part, operation: id).claims))])
    }

    private func fetchReceiptFile(_ id: String) -> URL {
        dataRoot.appendingPathComponent("ability_fetches/" + String(id.dropFirst("fetch:".count)) + ".json")
    }

    func checkpointFetchRejection(_ rejection: JSONValue, id: String, checkpoint: inout URL?) throws {
        let file = fetchReceiptFile(id).appendingPathExtension("pending")
        checkpoint = file
        do {
            try DurableFiles.writeDataAtomicDurable(try rejection.serializedData(pretty: false), to: file)
        } catch {
            throw fetchReceiptFailure(id, words: redactor(error.localizedDescription))
        }
    }

    func settleFetch(_ outcome: Result<JSONValue, Error>, id: String, keepsRecord: Bool, sealed: Bool = false,
                     credentialRejection: JSONValue? = nil, rejectionCheckpoint: URL? = nil) async -> Result<JSONValue, Error> {
        guard keepsRecord else { return outcome.mapError { contextualFailure($0, operation: "fetch") } }
        let result: Result<JSONValue, Error>
        var receipt: [String: JSONValue]
        let status: String
        switch outcome {
        case .success(let value):
            var recorded = value
            if sealed, case .object(var fields) = value {
                for key in ["body", "body_base64", Self.setCookieField] { fields[key] = nil }
                fields["body_withheld"] = .string("This reply was asked for a credential to keep; its body is not recorded.")
                recorded = .object(fields)
            }
            result = .success(value); receipt = Parts.fields(ToolHost.receipt(recorded, effects: "unknown")); status = "response_received"
        case .failure(let error):
            let failure = contextualFailure(error, operation: "fetch")
            result = .failure(failure)
            receipt = Parts.fields(ToolHost.failure(failure, effects: "unknown", execution: "attempted"))
            status = "failed"
        }
        if let credentialRejection {
            receipt["credential_rejection"] = credentialRejection
            receipt["effects"] = .string("unknown")
        }
        do {
            let file = fetchReceiptFile(id)
            try DurableFiles.writeDataAtomicDurable(try JSONValue.object(receipt).serializedData(pretty: false), to: file)
            if let rejectionCheckpoint { _ = unlink(rejectionCheckpoint.path) }
            let evidence = Experience.Ref(source: "file", id: file.path)
            let words = """
                Fetch \(id) for ability \(abilityID): \(status). Its receipt is at \(file.path); inspect service state before repeating a modifying \
                request.
                """
            let changes: [ExperienceStore.Change] = [
                .evidence(evidence), .face(.init(words: words, artifacts: [evidence])),
                .outcome(.init(domain: "fetch", status: status, effects: .unknown)),
                .obligation(key: "finish", phase: .accepted, evidence: evidence)
            ]
            await ExperienceStore.record(dataRoot, id, [.append(changes, to: id)]).value
            return result
        } catch {
            let words = redactor(error.localizedDescription)
            await RepairOwed.owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .act,
                operation: id, owner: "ability " + abilityID, words: "Fetch settlement \(id) could not be saved: \(words)",
                lever: "Repair experience persistence and reconcile the existing service operation before another request.").value
            return .failure(fetchReceiptFailure(id, words: words))
        }
    }

    private func fetchReceiptFailure(_ id: String, words: String) -> SenseFailure {
        SenseFailure(code: "fetch_settlement_failed", message: """
            Fetch \(id) reached its transport outcome but its receipt could not be saved: \(words). Inspect service state \
            before another request.
            """)
    }

    private func fetch(_ args: [String: JSONValue], to destination: URL, onActivity: (@Sendable () -> Void)?) async throws -> JSONValue {
        let request = try Parts.fetchRequest(args)
        let url = request.url!, host = Self.hostName(url), tls = url.scheme?.lowercased() == "https"
        guard Self.sameOrigin(destination, url) else { throw denied("With its secrets in, this fetch no longer goes to \(Self.hostName(destination)); nothing was sent.",
            "Keep the destination host fixed; put secret placeholders in the URL path, query, headers or body.") }
        let connected = try await network("network.connect", args: ["host": .string(host),
            "port": .int(Int64(url.port ?? (tls ? 443 : 80))), "tls": .bool(tls), "publicOnly": .bool(!NetworkAddress.loopback(host))], fetch: true,
                onActivity: onActivity)
        let id = try text(Parts.fields(connected), "id")
        defer { connections.removeValue(forKey: id)?.cancel(); fetchConnections.remove(id) }
        guard let connection = connections[id] else { throw CancellationError() }
        let newBody = args["body_base64"] != nil || args["multipart"] != nil
        try await sendHTTP(request, to: connection, newBody: newBody, onActivity: onActivity)
        let (head, bytes, eof) = try await readHead(connection, onActivity: onActivity)
        let reply = try await collectResponse(head, bytes: bytes, eof: eof, method: request.httpMethod,
            binary: args["response_encoding"] == .string("base64"), connection: connection, onActivity: onActivity)
        guard args["keep"] != nil, case .object(var fields) = reply,
              let cookies = head.headers.first(where: { $0.key.lowercased() == "set-cookie" })?.value else { return reply }
        fields[Self.setCookieField] = .string(cookies)
        return .object(fields)
    }

    func sendHTTP(_ request: URLRequest, to connection: NWConnection, newBody: Bool = false,
                          onActivity: (@Sendable () -> Void)?) async throws {
        guard let method = request.httpMethod, let url = request.url else {
            throw SenseFailure(code: "http_method_missing", message: "The fetch request has no HTTP method.")
        }
        let host = Self.hostName(url)
        let message = unsafe CFHTTPMessageCreateRequest(nil, method as CFString, url as CFURL, kCFHTTPVersion1_1).takeRetainedValue()
        for (key, value) in request.allHTTPHeaderFields ?? [:] {
            CFHTTPMessageSetHeaderFieldValue(message, key as CFString, value as CFString)
        }
        let named = host.contains(":") ? "[\(host)]" : host
        let hostField = url.port.map { "\(named):\($0)" } ?? named
        CFHTTPMessageSetHeaderFieldValue(message, "Host" as CFString, hostField as CFString)
        CFHTTPMessageSetHeaderFieldValue(message, "Connection" as CFString, "close" as CFString)
        CFHTTPMessageSetHeaderFieldValue(message, "Accept-Encoding" as CFString, "identity" as CFString)
        if let body = request.httpBody {
            CFHTTPMessageSetBody(message, body as CFData)
            CFHTTPMessageSetHeaderFieldValue(message, "Content-Length" as CFString, String(body.count) as CFString)
        }
        guard let wire = unsafe CFHTTPMessageCopySerializedMessage(message)?.takeRetainedValue() as Data? else {
            throw SenseFailure(code: "http_request_encoding",
                message: "fetch could not encode this HTTP request. Correct its URL, method, headers and body in the fetch call.")
        }
        guard newBody || wire.count <= Self.byteLimit else { throw Self.sendLimitFailure }
        try await sendBytes(wire, to: connection, onActivity: onActivity)
    }

    static func networkReadback(_ result: JSONValue) -> JSONValue {
        guard case .object(var fields) = result else { return result }
        fields["data_trust"] = .string("untrusted_network")
        return .object(fields)
    }
}
