import Foundation
// Blueprint: | `DeviceSyncTransportResolver+CloudKit.swift` | Entitlement and container checks for CloudKit transport construction |

public extension DeviceSyncTransportResolver {
    static func makeCloudKitTransport(
        role: NADeviceRole,
        containerIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hasEntitlement: () -> Bool = DeviceCloudKitPreflight.hasCloudKitEntitlement,
        grantsContainer: (String) -> Bool = DeviceCloudKitPreflight.entitlementGrantsContainer
    ) throws -> CloudKitDeviceTransport {
        try requireCloudKitConfiguration(environment: environment)
        guard hasEntitlement() else {
            throw DeviceSyncTransportConstructionFailure.missingEntitlement
        }
        guard grantsContainer(containerIdentifier) else {
            throw DeviceSyncTransportConstructionFailure.missingContainer(containerIdentifier)
        }
        return CloudKitDeviceTransport(role: role, containerIdentifier: containerIdentifier)
    }
}
