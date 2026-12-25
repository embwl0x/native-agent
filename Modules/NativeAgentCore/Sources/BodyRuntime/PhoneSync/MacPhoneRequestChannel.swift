import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacPhoneRequestChannel.swift` | Each call waits only for its own send and answer. Leaving the call releases its waiter and leaves the request with the zone. |

@MainActor
public final class MacPhoneRequestChannel {
    private weak var bridge: iCloudBridge?
    private final class Pending {
        let sent = ScopedWaiter()
        let done = ScopedWaiter()
        var sending: Task<Void, Never>?
        var result: Result<PhoneRequestResult, Error>?
    }
    private var pending: [String: Pending] = [:]

    init(bridge: iCloudBridge) { self.bridge = bridge }

    public func request(_ request: PhoneRequest, basedOn readID: String?) async throws -> PhoneRequestResult {
        guard request.kind.isSettings else { throw DeviceSyncError.conflict }
        let response = try send(request, basedOn: readID)
        defer { pending[request.id] = nil }
        await response.done.park()
        guard let result = response.result else { throw CancellationError() }
        return try result.get()
    }

    struct Response: Sendable {
        let reply: PhoneRequestResult?
        let alert: String
    }

    func ask(_ request: PhoneRequest, turn: Turn, stay: Duration, deadline: ContinuousClock.Instant?) async throws -> Response {
        let response = try send(request, turn: turn)
        defer { pending[request.id] = nil }
        try await sent(response, request, deadline)
        var alert = "not needed"
        if response.result == nil, let bridge {
            alert = await Self.alert(request, bridge: bridge)
            if bridge.sync.phonesLooking.isAny {
                let end = ContinuousClock.now.advanced(by: stay)
                await response.done.park(budget: .init(deadline: deadline.map { min($0, end) } ?? end))
            }
        }
        if let result = response.result { return Response(reply: try result.get(), alert: alert) }
        try Task.checkCancellation()
        return Response(reply: nil, alert: alert)
    }

    private static func alert(_ request: PhoneRequest, bridge: iCloudBridge) async -> String {
        guard NotificationChannelPreference.push() else { return "not sent: iPhone notifications are off" }
        do {
            if let end = try AttentionRouter.quietHoursEnd(at: Date(), dataRoot: bridge.sync.dataRoot) {
                return "not sent: quiet hours until " + end.formatted(date: .omitted, time: .shortened)
            }
            try await bridge.sync.relay.sendNotification(userInfo: [
                "screen": PhoneRequest.alertScreen, "itemId": request.id, "source": "phone_request", "kind": request.kind.rawValue])
            return "sent"
        } catch {
            nativeLog("[PhoneRequest] the alert for ask %@ is unconfirmed: %@", request.id, error.localizedDescription)
            return "unconfirmed: " + error.localizedDescription
        }
    }

    func withdraw(_ id: String, deadline: ContinuousClock.Instant?) async throws {
        let request = PhoneRequest(withdrawing: id)
        let response = try send(request)
        defer { pending[request.id] = nil }
        try await sent(response, request, deadline)
        if let held = pending[id], held.result == nil {
            held.result = .failure(DeviceSyncError.underlying(message: "The ask was taken back."))
            held.sent.resume()
            held.done.resume()
        }
    }

    private func sent(_ response: Pending, _ request: PhoneRequest, _ deadline: ContinuousClock.Instant?) async throws {
        await response.sent.park(budget: .init(deadline: deadline))
        if let result = response.result { _ = try result.get(); return }
        try Task.checkCancellation()
        guard response.sending == nil else {
            throw DeviceSyncSendOutcomeUnknown(message: "The phone has not confirmed \(request.params["request"] ?? request.id). Its answer still comes back.")
        }
    }

    private func send(_ request: PhoneRequest, turn: Turn? = nil, basedOn readID: String? = nil) throws -> Pending {
        try Task.checkCancellation()
        guard let bridge, bridge.usesCloudKitDeviceTransport else { throw DeviceSyncError.notConfigured }
        if let blocker = request.kind.isSettings ? bridge.phoneRequestBlocker : bridge.phoneAskBlocker {
            throw ToolFailureError(blocker, effects: .none, code: "phone_reachability_unconfirmed", status: .refused)
        }
        guard pending[request.id] == nil else { throw DeviceSyncError.conflict }
        let response = Pending()
        pending[request.id] = response
        response.sending = Task {
            defer { response.sending = nil; response.sent.resume() }
            do {
                let integration = MacIntegrationID.notifyMobile
                let name = MacIntegrationID.displayName(for: integration)
                let tap = "Trust > Apps and features > \(name) > Write"
                guard try await MacIntegrationPermissionStore(dataRoot: bridge.sync.dataRoot).allows(integration, mode: .write) else {
                    throw ToolFailureError("operator_permission_off: \(name) Write is off. Only the owner can enable \(tap).",
                        effects: .none, owner: "security/mac_integration_permissions.json \(integration).write",
                        tap: tap, personDecides: true, code: "operator_permission_off", status: .refused,
                        instruction: "Only the owner can enable this switch.")
                }
                guard pending[request.id] === response else { return }
                try await bridge.sync.zone.issue(request, turn: turn, basedOn: readID)
            } catch {
                if response.result == nil { response.result = .failure(error) }
                response.done.resume()
            }
        }
        return response
    }

    func accept(_ result: PhoneRequestResult) -> Bool {
        guard let value = pending[result.requestID], value.result == nil else { return false }
        value.result = .success(result)
        value.sent.resume()
        value.done.resume()
        return true
    }

    func retire(_ id: String) {
        guard let value = pending[id], value.result == nil else { return }
        value.result = .failure(DeviceSyncError.underlying(message: "The pairing ended. The phone's outcome is unknown."))
        value.sent.resume()
        value.done.resume()
    }

    func stop() {
        for value in pending.values {
            if value.result == nil {
                value.result = .failure(DeviceSyncError.underlying(message: "Sync stopped before the phone confirmed its answer."))
            }
            value.sending?.cancel()
            value.sent.resume()
            value.done.resume()
        }
        pending.removeAll()
    }
}
