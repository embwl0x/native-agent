import Foundation
// Blueprint: | `ZoneLetter.swift` | A letter between the Mac and a phone: its message in the record, or, when it is long, in a file beside it that is taken away with it |

public struct ZoneLetter: Sendable {
    public let message: BridgeMessage
    public let whole: ZoneMessage.File?

    public static func things(for message: BridgeMessage, pen: ZoneThing.Pen, secret: Data, in folder: URL) throws -> [ZoneThing] {
        let name = ZoneName.letter(message.id)
        let letter = try ZoneThing(name: name, kind: .letter, pen: pen, session: message.sessionID, ZoneLetter(message: message, whole: nil),
                                   at: message.timestamp)
        guard letter.body.utf8.count > ZoneThing.contentLimit else { return [letter.sealed(with: secret)] }
        let (file, whole) = try ZoneMessage.File.holding(message, of: name, pen: pen, session: message.sessionID, secret: secret, in: folder)
        let start = BridgeMessage(id: message.id, sender: message.sender, timestamp: message.timestamp, text: "", handed: nil,
                                  sessionID: message.sessionID, correlationID: message.correlationID,
                                  metadata: message.metadata?.filter { $0.value.utf8.count <= 1024 }, attachments: nil, signature: nil)
        return [file, try ZoneThing(name: name, kind: .letter, pen: pen, session: message.sessionID, ZoneLetter(message: start, whole: whole),
                                    at: message.timestamp).sealed(with: secret)]
    }

    public static func message(in letter: ZoneThing, through transport: CloudKitDeviceTransport, zone: String) async throws -> BridgeMessage? {
        guard let read = try? letter.read(ZoneLetter.self) else { return nil }
        guard let whole = read.whole else { return read.message }
        do { return try await whole.message(ZoneName.file(0, of: letter.name), in: zone, through: transport) }
        catch ZoneFailure.gone { return nil }
    }
}

extension ZoneLetter: Codable {
    private enum CodingKeys: String, CodingKey { case whole }

    public init(from decoder: Decoder) throws {
        message = try ZoneSent(from: decoder).message
        whole = try decoder.container(keyedBy: CodingKeys.self).known(.whole)
    }

    public func encode(to encoder: Encoder) throws {
        try message.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(whole, forKey: .whole)
    }
}

extension ZoneMessage.File {
    public static let whole = "whole"
    public static let wholeWords = "whole.words"

    public var isWhole: Bool { attachment == Self.whole }

    static func holding(_ message: BridgeMessage, at index: Int = 0, of name: String, pen: ZoneThing.Pen, session: String?, secret: Data,
                        in folder: URL) throws -> (thing: ZoneThing, file: ZoneMessage.File) {
        try holding(try JSONEncoder().encode(message), attachment: whole, named: "", at: index, of: name, pen: pen, session: session, secret: secret, in: folder)
    }

    static func holding(_ data: Data, attachment: String, named title: String, at index: Int, of name: String, pen: ZoneThing.Pen, session: String?,
                        secret: Data, in folder: URL) throws -> (thing: ZoneThing, file: ZoneMessage.File) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "file-\(index)")
        try data.write(to: url)
        let file = ZoneMessage.File(attachment: attachment, name: title, bytes: data.count, sha256: SHA256Hex.of(data))
        return (ZoneThing(name: ZoneName.file(index, of: name), kind: .file, pen: pen, session: session, body: try ZoneThing.text(file), file: url)
            .sealed(with: secret), file)
    }

    public func message(_ name: String, in zone: String, through transport: CloudKitDeviceTransport) async throws -> BridgeMessage? {
        let url = FileManager.default.temporaryDirectory.appending(path: "whole-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try await transport.fetchZoneFile(name, in: zone, to: url)
        let data = try Data(contentsOf: url)
        guard SHA256Hex.of(data) == sha256 else { return nil }
        return try? JSONDecoder().decode(BridgeMessage.self, from: data)
    }
}
