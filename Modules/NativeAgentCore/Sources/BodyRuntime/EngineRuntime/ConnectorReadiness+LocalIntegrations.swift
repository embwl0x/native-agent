import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ConnectorReadiness+LocalIntegrations.swift` | Read local connector proof and readiness |

extension ConnectorReadiness {
    static func isProven(id: String, root: URL, platform: AppConnectorStatusPlatform) async throws -> Bool {
        let rows = try await readConnectorRecords(root: root, platform: platform)
        let row = rows.first { $0.id == id }
        if row?.healthStatus == "ok" { return true }
        // Owners without registry rows need their own successful receipt within the same window.
        if row == nil, let proof = try ConnectorProofLedger.latestByConnector(root: root)[ConnectorProofLedger.canonicalID(id)],
           proof.succeeded, Date().timeIntervalSince(proof.at) < ConnectorHealthDecay.provenWindow {
            return true
        }
        return false
    }
}

/// Share checked pairing authority; optional APNS wakes do not determine notification support.
extension ConnectorReadiness {
    static func mobilePushStatus(deviceSync: DeviceSync) async -> [String: JSONValue] {
        guard NotificationChannelPreference.push() else {
            return ["status": .string("off"), "nextStep": .string("Turn on Deliver to the phone in Settings.")]
        }
        do {
            let phone = try await deviceSync.apns.notificationReadiness(dataRoot: deviceSync.dataRoot)
            return ["status": .string(phone.supported ? "ready" : "needs_setup"),
                    "nextStep": .string(phone.supported ? phone.detail : "Pair the companion iPhone app with this Mac.")]
        } catch {
            return ["status": .string("unavailable"), "nextStep": .string(error.localizedDescription)]
        }
    }
}
