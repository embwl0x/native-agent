import Foundation
// Blueprint: | `NAMacPresence.swift` | Mac presence renewal and phone contact window |

/// Presence renews within the phone's contact window; incoming reads keep their own pace because pushes are hints.
public enum NAMacPresence {
    public static let receiveInterval: TimeInterval = 20
    /// One minute remains for CloudKit acceptance and the foreground phone's next contact read.
    public static let beat: TimeInterval = 240
    public static let phoneWindow: TimeInterval = 300
}
