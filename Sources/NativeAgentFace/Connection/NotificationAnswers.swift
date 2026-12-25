import Foundation
import NativeAgentShared
// Blueprint: | `NotificationAnswers.swift` | `NotificationAnswers`: what the user did on a notification that this window heard, handed on once the body is connected; words they typed are kept in this window's own preferences from that moment until the body says it has them, and handed again when the window next opens |

@MainActor
final class NotificationAnswers {
    static let shared = NotificationAnswers()
    private static let key = "notificationAnswers"
    private var sending: Set<UUID> = []

    private var kept: [String: Data] {
        get { UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Data] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }

    func take(_ response: NotificationResponse) {
        if response.text?.allSatisfy(\.isWhitespace) == false {
            do { kept[response.press.uuidString] = try JSONEncoder().encode(response) } catch { said(error) }
        }
        send(response)
    }

    func sendKept() {
        for row in kept.values {
            do { send(try JSONDecoder().decode(NotificationResponse.self, from: row)) } catch { said(error) }
        }
    }

    private func send(_ response: NotificationResponse) {
        guard sending.insert(response.press).inserted else { return }
        let client = FaceSession.shared.client
        client.whenConnected {
            Task { @MainActor in
                do {
                    try await client.act(.notificationResponse(response)).checkedAcknowledgement()
                    self.kept[response.press.uuidString] = nil
                } catch { self.said(error) }
            }
        }
    }

    private func said(_ error: any Error) {
        FaceSession.shared.model.setFailureStatus(error, action: "pass on what you did on a notification")
    }
}
