// Blueprint: | `NADeviceSyncRecordType.swift` | CloudKit device-sync record families |

public enum NADeviceSyncRecordType {
    public static let chatMessage = "NAChatMessage"
    /// Explicit user-visible notifications. Kept separate from chat so exactly one CloudKit subscription projects each record into an APNS alert.
    public static let notification = "NANotification"
    public static let pairingDevice = "NAPairingDevice"
    public static let status = "NAStatus"
}
