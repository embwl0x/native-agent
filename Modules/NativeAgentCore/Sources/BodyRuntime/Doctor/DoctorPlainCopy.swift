import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `DoctorPlainCopy.swift` | Render Doctor status as plain text |

public enum DoctorPlainCopy {
    public static func bucket(for status: String) -> String {
        switch status.lowercased() {
        case "ok", "done", "passed", "succeeded", "active", "valid", "ready", "scheduled":
            return "healthy"
        case "warn", "warning", "blocked", "needs_setup", "planned", "interrupted", "disabled":
            return "warning"
        case "fail", "failed", "error", "timeout", "quarantined":
            return "failing"
        case "unmeasured":
            return "reading"
        case "unread":
            return status.lowercased()
        case "off", "not needed":
            return status.lowercased()
        default:
            return "unclear"
        }
    }

    public static func friendlyLoopName(_ loopId: String) -> String {
        let spaced = loopId
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .replacingOccurrences(of: "offdisk", with: "off-disk")
        guard let first = spaced.first else { return loopId }
        return String(first).uppercased() + spaced.dropFirst()
    }
}
