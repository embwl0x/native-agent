import Foundation
import NativeAgentShared
// Blueprint: | `NotificationAnswers.swift` | `NotificationAnswers`: what the user did on a notification that this window heard, handed on once the body is connected; words they typed are kept in this window's own preferences from that moment until the body says it has them, and handed again when the window next opens |

private extension NotificationResponse {
    var carriesWords: Bool { text?.allSatisfy(\.isWhitespace) == false }
}

@MainActor
final class NotificationAnswers {
    static let shared = NotificationAnswers()
    private static let key = "notificationAnswers"
    private var sending: Set<UUID> = []

    private func kept() throws -> [String: Any] {
        guard let raw = UserDefaults.standard.object(forKey: Self.key) else { return [:] }
        guard let rows = raw as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        return rows
    }

    private func store(_ data: Data?, for press: UUID) throws {
        let key = press.uuidString, defaults = UserDefaults.standard
        var rows = try kept()
        rows[key] = data
        defaults.set(rows, forKey: Self.key)
        guard defaults.synchronize(), let written = defaults.dictionary(forKey: Self.key),
              data == nil ? written[key] == nil : written[key] as? Data == data else { throw CocoaError(.fileWriteUnknown) }
    }

    func take(_ response: NotificationResponse) {
        if response.carriesWords {
            do { try store(JSONEncoder().encode(response), for: response.press) }
            catch { return said(error) }
        }
        send(response)
    }

    func sendKept() {
        do {
            for (key, row) in try kept() {
                do {
                    guard let data = row as? Data else { throw CocoaError(.fileReadCorruptFile) }
                    let response = try JSONDecoder().decode(NotificationResponse.self, from: data)
                    guard response.press.uuidString == key else { throw CocoaError(.fileReadCorruptFile) }
                    send(response)
                } catch { said(error) }
            }
        } catch { said(error) }
    }

    private func send(_ response: NotificationResponse) {
        guard sending.insert(response.press).inserted else { return }
        let client = FaceSession.shared.client
        client.whenConnected {
            Task { @MainActor in
                defer { self.sending.remove(response.press) }
                do {
                    try await client.act(.notificationResponse(response)).checkedAcknowledgement()
                    if response.carriesWords { try self.store(nil, for: response.press) }
                } catch { self.said(error) }
            }
        }
    }

    private func said(_ error: any Error) {
        FaceSession.shared.model.setFailureStatus(error, action: "pass on what you did on a notification")
    }
}
