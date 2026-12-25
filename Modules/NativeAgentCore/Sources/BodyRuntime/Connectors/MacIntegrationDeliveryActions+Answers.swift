import Foundation
import MacNerves
import PersistenceCore
// Blueprint: | `MacIntegrationDeliveryActions+Answers.swift` | What an ask of the phone and a notification on either device answer with |

struct PhoneAnswer: DoorAnswer {
    let requestId: String
    var values: [String: String]?
    var pictures: [PictureFile]?
    var message: String?
    var alert: String?
    var waitDetail: String?
}

struct NoticeDelivery: DoorAnswer {
    let delivery: String
    let notificationId: String
    var message: String?
    var deferredUntil: String?
    var visibleAlertsEnabled: Bool?
    var authorizationStatus: String?
    var bridgeMessageId: String?
    var apnsAccepted: Bool?
    var apnsErrors: [String]?

    static func held(_ fields: [String: JSONValue], id: String) throws -> [String: JSONValue] {
        try Self(delivery: "deferred", notificationId: id, message: fields["message"]?.stringValue, deferredUntil: fields["deferredUntil"]?.stringValue)
            .fields().merging(["status": .string("held"), "ok": .bool(true), "effects": .string("occurred")]) { own, _ in own }
    }
}
