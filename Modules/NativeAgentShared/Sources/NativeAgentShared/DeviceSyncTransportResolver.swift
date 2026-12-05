import Foundation
// Blueprint: | `DeviceSyncTransportResolver.swift` | Checked device-sync transport configuration |

public enum DeviceSyncTransportResolver {
    public static let envKey = "NATIVE_AGENT_DEVICE_SYNC"
    public static let infoKey = "NativeAgentDeviceSync"

    /// The current transport must be explicitly configured. A missing or invalid transport value never selects another data plane.
    public static func requireCloudKitConfiguration(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        infoValue: String? = Bundle.main.object(forInfoDictionaryKey: infoKey) as? String
    ) throws {
        let chosen = environment[envKey] ?? infoValue
        guard chosen?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "cloudkit" else {
            throw DeviceSyncTransportConstructionFailure.unsupportedSelection(chosen)
        }
    }
}
