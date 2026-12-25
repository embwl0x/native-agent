import Foundation
import PersistenceCore
import NativeAgentShared
import NativeAgentCore
import DeskCore
import CoreGraphics
// Blueprint: | `MacControl+Notification.swift` | Notification posting through the app's injected banner exit with truthful unverified acceptance |

extension MacControl {

    func handleNotify(_ body: [String: JSONValue]) async throws -> MacControlResult {
        let title = body["title"]?.stringValue ?? ""
        let message = body["message"]?.stringValue ?? ""
        let sound = body["sound"]?.stringValue
        if title.isEmpty && message.isEmpty {
            throw MacControlError.missingField("title or message")
        }
        let started = now()
        let receipt: NotificationPostReceipt
        do {
            guard let notificationCenterAdapter else {
                throw MacControlError.notificationFailed("no Mac notification poster is wired into this client")
            }
            receipt = try await notificationCenterAdapter.postNotificationReceipt(
                title: title,
                message: message,
                soundName: sound
            )
        } catch {
            return MacControlResult(
                ok: false,
                action: "notify",
                output: .object(["title": .string(title), "message": .string(message)]),
                error: "notify failed: \(error)",
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        if var held = receipt.delivery.deferredFields {
            held["notificationId"] = receipt.requestIdentifier.map(JSONValue.string) ?? .null
            return MacControlResult(ok: true, action: "notify", output: .object(held), error: nil, durationMs: durationMs)
        }
        switch receipt.delivery {
        case .unknown(_, let reason):
            return MacControlResult(ok: false, action: "notify", output: .object([
                "status": .string("outcome_unknown"), "effects": .string("unknown"), "retryable": .bool(false),
                "notificationId": receipt.requestIdentifier.map(JSONValue.string) ?? .null,
                "message": .string(reason),
            ]), error: "notification_unconfirmed", durationMs: durationMs, httpStatus: 409,
                operationState: .outcomeUnknown, verification: .unverified)
        case .notDelivered(let reason), .suppressed(let reason):
            return MacControlResult(ok: false, action: "notify", output: .object([
                "title": .string(title), "message": .string(message),
            ]), error: "notify failed: \(reason)", durationMs: durationMs)
        case .delivered, .deferred, .waiting:
            break
        }
        let receiptFields: [String: JSONValue] = [
            "submission": .string("accepted_for_delivery"),
            "access": receipt.authorization.map { .string($0.rawValue) } ?? .null,
            "request_id": receipt.requestIdentifier.map { .string($0) } ?? .null,
            "delivery_observed": .bool(false),
        ]
        let outputFields: [String: JSONValue] = [
            "title": .string(title),
            "message": .string(message),
            "sound": sound.map { .string($0) } ?? .null,
            "receipt": .object(receiptFields),
        ]
        return MacControlResult(
            ok: true,
            action: "notify",
            output: .object(outputFields),
            error: nil,
            durationMs: durationMs
        )
    }
}
