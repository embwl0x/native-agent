import Foundation
import NativeAgentShared
// Blueprint: | `MacSyncActionRouter+Notifications.swift` | Phone push registration and exact work-activity state and registration. |

extension MacSyncActionRouter {
    func workActivityStateResponse(_ action: InboxAction) async throws -> [String: String] {
        let payload = action.payload
        guard let encoded = payload["workIds"] else {
            return ["status": "error", "ok": "false", "message": "Work state needs its exact work identities."]
        }
        let root = sync.dataRoot
        return try await Task.detached {
            let ids = try JSONDecoder().decode([String].self, from: Data(encoded.utf8))
            guard !ids.isEmpty, ids.count <= 64, ids.allSatisfy({ $0.hasPrefix("turn:") && $0.count > 5 && $0.count <= 512 }) else {
                return ["status": "error", "ok": "false", "message": "Invalid work identities."]
            }
            var rows: [MobileWorkActivity] = []
            for id in Set(ids).sorted() {
                rows.append(try await MacSyncEngine.workActivity(id, dataRoot: root))
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return ["status": "ok", "ok": "true", "activities": String(decoding: try encoder.encode(rows), as: UTF8.self)]
        }.value
    }

    func registerWorkActivityResponse(_ action: InboxAction) async throws -> [String: String] {
        let payload = action.payload
        guard let deviceID = payload["deviceId"], !deviceID.isEmpty,
              let enabled = payload["enabled"], ["true", "false"].contains(enabled),
              let environment = payload["environment"],
              let bundleID = payload["bundleId"], !bundleID.isEmpty else {
            return ["status": "error", "message": "Invalid Live Activity registration"]
        }
        for key in ["startToken", "activityToken"] {
            if let token = payload[key], !token.isEmpty,
               (token.count > 512 || !token.allSatisfy(\.isHexDigit)) {
                return ["status": "error", "message": "Invalid Live Activity token"]
            }
        }
        let observedWorkIDs: Set<String>?
        if let inventory = payload["observedWorkIds"] {
            let ids = try JSONDecoder().decode([String].self, from: Data(inventory.utf8))
            guard ids.count <= 64, ids.allSatisfy({ !$0.isEmpty && $0.count <= 512 }) else {
                return ["status": "error", "message": "Invalid Live Activity inventory"]
            }
            observedWorkIDs = Set(ids)
        } else { observedWorkIDs = nil }
        try await MacSyncMobileNotificationRelay.storeWorkActivityRegistration(
            deviceID: deviceID, enabled: enabled == "true", environment: environment, bundleID: bundleID,
            startToken: payload["startToken"], workID: payload["workId"],
            activityToken: payload["activityToken"].flatMap { $0.isEmpty ? nil : $0 },
            observedWorkIDs: observedWorkIDs, dataRoot: sync.dataRoot)
        sync.engine.requestWorkActivityPublication()
        return ["status": "ok", "ok": "true"]
    }

    func registerPushTokenResponse(_ action: InboxAction) async throws -> [String: String] {
        let payload = action.payload
        let token = (payload["token"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            return ["status": "error", "message": "Missing push device token"]
        }
        guard let deviceId = payload["deviceId"], !deviceId.isEmpty,
              let environment = payload["environment"],
              let bundleId = payload["bundleId"], !bundleId.isEmpty else {
            return ["status": "error", "message": "Push registration requires deviceId, environment and bundleId"]
        }
        try await MacSyncMobileNotificationRelay.storePushToken(
            deviceId: deviceId,
            pairedDeviceID: action.clientId,
            token: token,
            environment: environment,
            bundleId: bundleId,
            dataRoot: sync.dataRoot
        )
        return [
            "status": "ok",
            "ok": "true",
            "stored": "true",
            "deviceId": deviceId,
            "environment": environment,
            "bundleId": bundleId,
            "tokenSuffix": String(token.suffix(8)),
            "tokenStore": "notifications/push_tokens.json",
        ]
    }
}
