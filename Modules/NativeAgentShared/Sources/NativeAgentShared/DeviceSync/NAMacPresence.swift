import Foundation
// Blueprint: | `NAMacPresence.swift` | Mac presence renewal, phone contact window and the word the Mac leaves with |

public enum NAMacPresence {
    public static let receiveInterval: TimeInterval = 20
    public static let beat: TimeInterval = 240
    public static let phoneWindow: TimeInterval = 300
    static let writeLimit: TimeInterval = 10

    public enum Word: String, Sendable {
        case here, asleep, restarting, closed

        public var line: String? {
            switch self {
            case .here: nil
            case .asleep: "Your Mac went to sleep"
            case .restarting: "NativeAgent began restarting on your Mac"
            case .closed: "I closed on your Mac"
            }
        }
    }
}
