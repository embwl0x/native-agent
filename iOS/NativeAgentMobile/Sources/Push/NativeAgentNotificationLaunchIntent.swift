import Foundation
// Blueprint: | `NativeAgentNotificationLaunchIntent.swift` | Durable notification destination and one-shot navigation |

struct NativeAgentNotificationLaunchIntent: Codable, Identifiable, Hashable {
    struct Staged: NotificationCenter.MainActorMessage {
        typealias Subject = NSObject
    }
    var id = UUID()
    let screen: String
    let sessionID: String?
    let taskID: String?
    private static let key = "NativeAgentMobile.pendingNotificationDestination"
    private static let allowedScreens: Set<String> = [
        "activity", "approvals", "inbox", "chat", "memories", "desk", "skills", "more",
        "mac_integration", "macintegration", "mac-integration",
    ]

    static var isPending: Bool { UserDefaults.standard.data(forKey: key) != nil }

    static func stage(screen: String?, sessionID: String? = nil, taskID: String? = nil) {
        let raw = screen?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? "activity"
        let screen = allowedScreens.contains(raw) ? raw : "activity"
        let session = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let intent = Self(screen: screen, sessionID: screen == "chat" ? session.flatMap { $0.isEmpty ? nil : $0 } : nil,
                          taskID: screen == "desk" ? taskID.flatMap { $0.isEmpty ? nil : $0 } : nil)
        UserDefaults.standard.set(try? JSONEncoder().encode(intent), forKey: key)
    }

    static func consume() -> Self? {
        defer { UserDefaults.standard.removeObject(forKey: key) }
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
