import Foundation
// Blueprint: | `AttachmentTransfer.swift` | Attachment identity and payload submitted for intake |

public struct AttachmentTransfer: Codable, Sendable, Equatable {
    public var attachment: FaceAttachment
    public init(attachment: FaceAttachment) {
        self.attachment = attachment
    }

    private enum CodingKeys: String, CodingKey { case payload, attachment, id, session }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if values.contains(.payload) {
            guard !values.contains(.attachment), !values.contains(.id), !values.contains(.session) else {
                throw DecodingError.dataCorruptedError(forKey: .payload, in: values, debugDescription: "Mixed attachment transfer formats.")
            }
            attachment = try values.decode(FaceAttachment.self, forKey: .payload)
        } else {
            _ = try values.decode(UUID.self, forKey: .id)
            _ = try values.decodeIfPresent(String.self, forKey: .session)
            attachment = try values.decode(FaceAttachment.self, forKey: .attachment)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(attachment, forKey: .payload)
    }
}
