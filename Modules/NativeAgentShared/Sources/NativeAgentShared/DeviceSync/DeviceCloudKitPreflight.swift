import Foundation
#if os(macOS)
import Security
#endif

// Blueprint: | `DeviceCloudKitPreflight.swift` | `DeviceCloudKitPreflight`: entitlement/container admission before constructing CKContainer |

public enum DeviceCloudKitPreflight {
    public static let iCloudServicesEntitlementKey = "com.apple.developer.icloud-services"
    public static let iCloudContainersEntitlementKey = "com.apple.developer.icloud-container-identifiers"

    public static func hasCloudKitEntitlement() -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let raw = SecTaskCopyValueForEntitlement(
                task, iCloudServicesEntitlementKey as CFString, nil)
        else { return false }
        if let services = raw as? [String] {
            return services.contains { $0.caseInsensitiveCompare("CloudKit") == .orderedSame }
        }
        if let service = raw as? String {
            return service.caseInsensitiveCompare("CloudKit") == .orderedSame
        }
        return false
        #elseif os(iOS) && targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }

    public static func entitlementGrantsContainer(_ containerIdentifier: String) -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let raw = SecTaskCopyValueForEntitlement(
                task, iCloudContainersEntitlementKey as CFString, nil),
              let ids = raw as? [String]
        else { return false }
        return ids.contains(containerIdentifier)
        #else
        return true
        #endif
    }
}
