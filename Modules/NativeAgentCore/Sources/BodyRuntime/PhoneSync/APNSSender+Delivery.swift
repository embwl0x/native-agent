import CryptoKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `APNSSender+Delivery.swift` | Transport-owned APNs fan-out, per-target receipts and confirmed token retirement. |
extension APNSSender {
    public func sendNotificationWake(
        userInfo: [String: String],
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) async -> (receipts: [APNSReceipt], errors: [String]) {
        let eventID = NativeAgentDeviceEventIdentity.notification(userInfo: userInfo)
        do {
            guard let config = try APNSConfig.loadIfPresent(from: dataRoot) else { return ([], []) }
            let registrations = try loadTokens(dataRoot: dataRoot, config: config)
            guard !registrations.tokens.isEmpty else {
                let errors = registrations.errors + ["No APNS device tokens are registered with enough topic/environment metadata."]
                return ([], errors)
            }
            let jwt = try providerToken(config)
            var eventUserInfo = userInfo
            eventUserInfo["eventId"] = eventID
            let payload = try Self.payload(userInfo: eventUserInfo)
            try Task.checkCancellation()
            return await Task.detached {
                await self.deliverWake(targets: registrations.tokens, jwt: jwt,
                    payload: payload, eventID: eventID, registrationErrors: registrations.errors, dataRoot: dataRoot)
            }.value
        } catch { return ([], [error.localizedDescription]) }
    }

    private struct WakeAttempt: Sendable {
        let target: APNSToken
        let apnsID = UUID().uuidString
        let startedAt = Date()

        func receipt(status: String, httpStatus: Int? = nil, response: String = "", error: String? = nil) -> APNSReceipt {
            APNSReceipt(
                apnsId: apnsID, createdAt: NativeTimestampFormat.plainZulu(startedAt),
                status: status, httpStatus: httpStatus, response: response,
                tokenSuffix: String(target.token.suffix(8)), deviceId: target.deviceId,
                pairedDeviceID: target.pairedDeviceID, tokenSource: "swift_push_tokens",
                tokenUpdatedAt: target.updatedAt, tokenAgeSeconds: APNSSender.tokenAgeSeconds(target.updatedAt, now: startedAt),
                environment: target.environment.rawValue, topic: target.bundleId, error: error)
        }
    }

    private func deliverWake(targets: [APNSToken], jwt: String, payload: Data,
                             eventID: String, registrationErrors: [String], dataRoot: URL) async -> (receipts: [APNSReceipt], errors: [String]) {
        let attempts = targets.map { WakeAttempt(target: $0) }
        let receipts = await withTaskGroup(of: APNSReceipt.self) { group in
            for attempt in attempts {
                group.addTask {
                    await self.sendOne(attempt: attempt, jwt: jwt, payload: payload, eventID: eventID)
                }
            }
            var receipts: [APNSReceipt] = []
            for await receipt in group { receipts.append(receipt) }
            return receipts
        }
        let errors = await pruneUnregisteredTokens(
            attempts: attempts, receipts: receipts, errors: registrationErrors + receipts.compactMap(\.error), dataRoot: dataRoot
        )
        return (receipts, errors)
    }
    private func pruneUnregisteredTokens(
        attempts: [WakeAttempt],
        receipts: [APNSReceipt],
        errors: [String],
        dataRoot: URL
    ) async -> [String] {
        var errors = errors
        for receipt in receipts where receipt.httpStatus == 410 {
            guard let body = try? JSONSerialization.jsonObject(with: Data(receipt.response.utf8)) as? [String: Any],
                  let millis = (body["timestamp"] as? NSNumber)?.doubleValue,
                  let attempt = attempts.first(where: { $0.apnsID == receipt.apnsId }) else { continue }
            do {
                try await MacSyncMobileNotificationRelay.prunePushToken(
                    attempt.target.token,
                    unregisteredAt: Date(timeIntervalSince1970: millis / 1000),
                    dataRoot: dataRoot
                )
            } catch {
                errors.append("Could not prune unregistered APNS token for \(receipt.deviceId): \(error.localizedDescription)")
            }
        }
        return errors
    }
    private func sendOne(
        attempt: WakeAttempt,
        jwt: String,
        payload: Data,
        eventID: String
    ) async -> APNSReceipt {
        let target = attempt.target

        do {
            let endpoint = "https://\(target.environment.host)/3/device/\(target.token)"
            guard let url = URL(string: endpoint) else {
                throw NSError(domain: "NativeAgentAPNS", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid APNS endpoint."
                ])
            }
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.httpMethod = "POST"
            request.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
            request.setValue(target.bundleId, forHTTPHeaderField: "apns-topic")
            request.setValue("background", forHTTPHeaderField: "apns-push-type")
            request.setValue("5", forHTTPHeaderField: "apns-priority")
            request.setValue(attempt.apnsID, forHTTPHeaderField: "apns-id")
            request.setValue(eventID, forHTTPHeaderField: "apns-collapse-id")
            request.httpBody = payload

            let (data, response) = try await deliverySession.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let status = response.statusCode
            let responseText = String(data: data, encoding: .utf8) ?? ""
            let ok = (200..<300).contains(status)
            let reason = ok ? nil : Self.rejectionReason(fromResponseBody: data)
            var errors: [String] = []
            if !ok { errors.append("APNS rejected: \(reason ?? responseText) (HTTP \(status)).") }
            do { try noteRejection(reason: reason, jwt: jwt) }
            catch { errors.append("Could not retain APNS credential rejection: \(error.localizedDescription)") }
            return attempt.receipt(status: ok ? "ok" : "failed", httpStatus: status,
                response: responseText, error: errors.isEmpty ? nil : errors.joined(separator: "; "))
        } catch {
            return attempt.receipt(status: "unknown", error: error.localizedDescription)
        }
    }
    private static func payload(
        userInfo: [String: String]
    ) throws -> Data {
        var payload: [String: Any] = ["nativeagent": userInfo]
        for (key, value) in userInfo {
            payload[key] = value
        }
        payload["aps"] = ["content-available": 1]
        payload["nativeAgentWake"] = "notification"
        if payload["screen"] == nil {
            payload["screen"] = "activity"
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }
    private static func tokenAgeSeconds(_ updatedAt: String?, now: Date) -> Int? {
        guard let updatedAt,
              let date = NativeTimestampFormat.parsePlainISO8601(updatedAt) else {
            return nil
        }
        return max(0, Int(now.timeIntervalSince(date)))
    }
}
