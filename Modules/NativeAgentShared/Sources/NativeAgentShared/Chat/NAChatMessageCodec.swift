import Foundation
// Blueprint: | `NAChatMessageCodec.swift` | CloudKit chat record encoding and decoding |

public enum NAChatMessageCodec {
    public static let recordIDMetadataKey = "cloudKitRecordID"

    public static let maxCloudKitRecordValueBytes = 800 * 1024
    public static let maxAssetPayloadBytes = 48 * 1024 * 1024

    public static func usesAsset(_ fields: NAChatMessageFields) -> Bool {
        if recordValueBytes(fields) > maxCloudKitRecordValueBytes { return true }
        return (try? decode(fields).attachments?.contains { $0.type == "audio" && !$0.base64.isEmpty }) == true
    }

    public static func recordValueBytes(_ fields: NAChatMessageFields) -> Int {
        fields.payloadJSON.utf8.count + fields.recordName.utf8.count + fields.text.utf8.count
            + (fields.sessionId?.utf8.count ?? 0) + fields.senderDevice.utf8.count
            + (fields.kind?.utf8.count ?? 0) + (fields.notificationTitle?.utf8.count ?? 0)
            + (fields.notificationScreen?.utf8.count ?? 0) + (fields.notificationEventID?.utf8.count ?? 0)
            + 4_096
    }

    public static func direction(forSender sender: String) -> NAChatDirection {
        sender.trimmingCharacters(in: .whitespaces).lowercased() == "mac" ? .mac2ios : .ios2mac
    }

    public static func encode(_ message: BridgeMessage) throws -> NAChatMessageFields {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(message)
        guard let payloadJSON = String(data: data, encoding: .utf8) else {
            throw DeviceSyncError.underlying(message: "BridgeMessage payload was not UTF-8 encodable")
        }
        let fields = NAChatMessageFields(
            recordName: message.metadata?[recordIDMetadataKey] ?? message.id,
            direction: direction(forSender: message.sender).rawValue,
            sessionId: message.sessionID,
            text: message.text,
            payloadJSON: payloadJSON,
            createdAt: NativeTimestampFormat.fractionalZulu(message.timestamp),
            senderDevice: message.sender,
            kind: message.metadata?["kind"],
            notificationTitle: message.metadata?["title"],
            notificationScreen: message.metadata?["userInfo.screen"],
            notificationEventID: message.metadata?["userInfo.eventId"]
        )
        let projectedRecordBytes = recordValueBytes(fields)
        let projectedScalarBytes = projectedRecordBytes - data.count
        let assetEligible = message.attachments?.isEmpty == false
            && message.attachments?.allSatisfy({ $0.byteSize > 0 && $0.byteSize <= ChatAttachmentTypeResolver.fileByteLimit }) == true
        guard projectedScalarBytes <= maxCloudKitRecordValueBytes,
              projectedRecordBytes <= maxCloudKitRecordValueBytes || (assetEligible && data.count <= maxAssetPayloadBytes) else {
            throw DeviceSyncError.payloadTooLarge(
                actualBytes: projectedRecordBytes,
                maximumBytes: assetEligible && projectedScalarBytes <= maxCloudKitRecordValueBytes
                    ? maxAssetPayloadBytes : maxCloudKitRecordValueBytes
            )
        }
        return fields
    }

    public static func decode(_ fields: NAChatMessageFields) throws -> BridgeMessage {
        guard let data = fields.payloadJSON.data(using: .utf8) else {
            throw DeviceSyncError.underlying(message: "record \(fields.recordName) had non-UTF-8 payloadJSON")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BridgeMessage.self, from: data)
    }


}

