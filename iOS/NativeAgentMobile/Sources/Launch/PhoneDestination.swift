import Foundation
import NativeAgentShared
// Blueprint: | `PhoneDestination.swift` | One typed place an alert, a card or the widget opens: a page, a conversation or one answer in it, a Desk task, a request, an ask for a photo or a place, or an Inbox item, with the pairing it came from and when it was sent; work saved to be opened by an earlier version opens its conversation, or Today when it had none |

struct PhoneDestination: Codable, Identifiable, Equatable, Sendable {
    enum Place: Codable, Equatable, Sendable {
        case alert(String)
        case page(String)
        case chat(String)
        case desk(String)
        case request(String)
        case ask(String)
        case item(String)
    }

    private enum CodingKeys: String, CodingKey { case id, place, pairing, since, message, event }

    private struct Earlier: Decodable {
        struct Work: Decodable {
            let session: String?
        }

        let work: Work
    }

    var id = UUID()
    let place: Place
    var pairing: String?
    var since: Date?
    var message: String?
    var event: String?

    init(_ place: Place, pairing: String? = nil, since: Date? = nil) {
        self.place = place
        self.pairing = pairing
        self.since = since
    }

    init(from decoder: any Decoder) throws {
        let kept = try decoder.container(keyedBy: CodingKeys.self)
        id = try kept.decode(UUID.self, forKey: .id)
        pairing = try kept.decodeIfPresent(String.self, forKey: .pairing)
        event = try kept.decodeIfPresent(String.self, forKey: .event)
        message = try kept.decodeIfPresent(String.self, forKey: .message)
        since = try kept.decodeIfPresent(Date.self, forKey: .since)
        if let earlier = try? kept.decode(Earlier.self, forKey: .place) {
            place = earlier.work.session.map(Place.chat) ?? .page("today")
        } else {
            place = try kept.decode(Place.self, forKey: .place)
        }
    }

    init(notification userInfo: [AnyHashable: Any], envelope: BridgeMessage? = nil) {
        func value(_ key: String, _ recordKey: String) -> String? {
            NativeAgentRemoteNotificationPayload.string(directKey: key, cloudKitRecordKey: recordKey, in: userInfo)
        }
        let screen = value("screen", "notificationScreen")?.lowercased() ?? "activity"
        let source = userInfo["source"] as? String
        let alert = NativeAgentRemoteNotificationPayload.eventID(in: userInfo)
        if let alert, source == nil || source == "notification_preparation_failed" {
            place = .alert(alert)
        } else if screen == "inbox", userInfo["source"] as? String == "inbox_digest" {
            place = .page("inbox")
        } else if let approval = value("approvalId", "notificationApprovalId") {
            place = .request(approval)
        } else if screen == "chat", let session = value("sessionId", "notificationSessionId") {
            place = .chat(session)
        } else if screen == "desk", let task = value("taskId", "notificationTaskId") {
            place = .desk(task)
        } else if screen == PhoneRequest.alertScreen, let ask = value("itemId", "notificationItemId") {
            place = .ask(ask)
        } else if screen == "inbox", let item = value("itemId", "notificationItemId") {
            place = .item(item)
        } else {
            place = .page(screen)
        }
        if case .item = place { event = alert }
        if case .request = place { event = alert }
        pairing = envelope?.metadata?[BridgeMessage.notificationPairingKey] ?? userInfo[BridgeMessage.notificationPairingKey] as? String
        since = envelope?.timestamp ?? (userInfo["notificationSentAt"] as? Double).map(Date.init(timeIntervalSince1970:))
        if case .chat(let session) = place, let metadata = envelope?.metadata, MobileNotificationRouting.replySession(metadata) == session {
            message = metadata["userInfo.messageId"]?.trimmedNonEmpty
        }
    }

    var conversation: String? { if case .chat(let session) = place { session } else { nil } }

    init?(link url: URL) {
        if let voice = PhoneGlance.voiceLink, url == voice {
            self.init(.page("chat"))
            return
        }
        guard url.scheme == PhoneGlance.linkScheme,
              let asked = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { asked.first { $0.name == name }?.value?.trimmedNonEmpty }
        guard let id = value("id"), let pairing = value("pairing") else { return nil }
        switch url.host() {
        case "chat": self.init(.chat(id))
        case "ask": self.init(.ask(id))
        case "request": self.init(.request(id))
        case "item": self.init(.item(id))
        case "desk": self.init(.desk(id))
        case "page": self.init(.page(id))
        default: return nil
        }
        self.pairing = pairing
        if case .chat = place { message = value("message") }
        since = value("since").flatMap(Double.init).flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
    }
}
