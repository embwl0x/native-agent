import Foundation
// Blueprint: | `UserPen.swift` | The one way the user's own message is written into the conversation's zone, by the phone app and its share sheet alike: whole with its files under its own name, words too long for its record in a file beside it, changed or taken back only until the Mac has taken it, and what stands there now handed back |

public struct UserPen: Sendable {
    public enum Wish: Sendable { case during(ZoneMessage.During), takeBack(BridgeMessage?) }
    public enum Outcome: Sendable { case moved, withdrawn, marked, taken, absent }

    private let secret: Data
    private let zone: String
    private let transport: CloudKitDeviceTransport

    public init(secret: Data, through transport: CloudKitDeviceTransport) {
        self.secret = secret
        zone = ZoneName.zone(pairing: secret)
        self.transport = transport
    }

    @concurrent
    public func say(_ message: BridgeMessage, during: ZoneMessage.During, pressed: Date, from device: ZoneDevice? = nil,
                    progress: (@Sendable (Double) -> Void)? = nil) async throws -> ZoneThing {
        guard let session = message.sessionID else {
            throw DeviceSyncError.underlying(message: "This message has no conversation to go to.")
        }
        let name = ZoneName.message(message.id, in: session)
        let folder = FileManager.default.temporaryDirectory.appending(path: "said-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        var things: [ZoneThing] = [], files: [ZoneMessage.File] = []
        func put(_ data: Data, as attachment: String, named title: String) throws {
            let (thing, file) = try ZoneMessage.File.holding(data, attachment: attachment, named: title, at: files.count, of: name, pen: .user,
                                                             session: session, secret: secret, in: folder)
            things.append(thing)
            files.append(file)
        }
        for attachment in message.attachments ?? [] where !attachment.base64.isEmpty {
            guard let data = Data(base64Encoded: attachment.base64) else { throw CocoaError(.fileReadCorruptFile) }
            try put(data, as: attachment.id, named: attachment.name ?? "")
        }
        var sent = Self.withoutBytes(message)
        if try ZoneThing.text(sent).utf8.count > ZoneThing.contentLimit {
            let words = Data([message.text, message.handed ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n").utf8)
            try put(try JSONEncoder().encode(sent), as: ZoneMessage.File.whole, named: "")
            try put(words, as: ZoneMessage.File.wholeWords, named: ChatMessageRecord.wholeName)
            sent = Self.start(of: sent, words: words.count)
        }
        var said = try ZoneThing(name: name, kind: .message, pen: .user, session: session,
                                 ZoneMessage(sent: sent, during: during, files: files.isEmpty ? nil : files, device: device,
                                             times: .init(pressed: pressed)), at: pressed).sealed(with: secret)
        do {
            said.saved = try await transport.saveZone(things + [said], in: zone, unlessChanged: true, outlivesApp: true, rings: true,
                                                      returning: name, progress: progress)
            return said
        } catch ZoneFailure.changed {
            guard let there = try await transport.zoneThing(name, in: zone), there.isSealed(with: secret) else { throw ZoneFailure.changed }
            guard let body = try? there.read(ZoneMessage.self), body.withdrawn != true else { throw ZoneFailure.changed }
            return there
        }
    }

    @concurrent
    public func change(_ name: String, to wish: Wish, known: ZoneThing?) async throws -> (thing: ZoneThing?, outcome: Outcome) {
        var there = known
        if there?.saved == nil { there = try await transport.zoneThing(name, in: zone) }
        while true {
            var next: ZoneThing
            let outcome: Outcome
            var files: [String] = []
            if let now = there {
                guard now.isSealed(with: secret) else { throw ZoneFailure.changed }
                guard now.pen == .user else { return (now, .taken) }
                guard var body = try? now.read(ZoneMessage.self) else { throw ZoneFailure.changed }
                guard body.withdrawn != true else { return (now, .marked) }
                switch wish {
                case .during(let during):
                    guard body.during != during else { return (now, .moved) }
                    body.during = during
                    outcome = .moved
                case .takeBack:
                    guard let sent = body.sent, let session = now.session, sent.sessionID == session,
                          ZoneName.message(sent.id, in: session) == name else { throw ZoneFailure.changed }
                    files = (body.files ?? []).indices.map { ZoneName.file($0, of: name) }
                    body.files = nil
                    body.withdrawn = true
                    outcome = .withdrawn
                }
                next = try ZoneThing(name: name, kind: .message, pen: .user, session: now.session, body, at: now.at, saved: now.saved)
            } else {
                guard case .takeBack(let sent?) = wish, let session = sent.sessionID else { return (nil, .absent) }
                var body = ZoneMessage(sent: Self.start(of: Self.withoutBytes(sent)), times: .init(pressed: sent.timestamp))
                body.withdrawn = true
                next = try ZoneThing(name: name, kind: .message, pen: .user, session: session, body, at: sent.timestamp)
                outcome = .marked
            }
            next = next.sealed(with: secret)
            do {
                next.saved = try await transport.saveZone([next], removing: files, in: zone, unlessChanged: true, rings: true, returning: name)
                return (next, outcome)
            } catch let failure as ZoneFailure where failure == .changed || failure == .gone {
                there = try await transport.zoneThing(name, in: zone)
                if there == nil, outcome == .marked { throw failure }
            }
        }
    }

    private static func start(of message: BridgeMessage, words: Int? = nil) -> BridgeMessage {
        let attachments = (message.attachments ?? []).map { attachment in
            var reference = attachment
            reference.utterance = nil
            return reference
        }
        let whole = words.map {
            [MultimodalAttachment(id: ZoneMessage.File.wholeWords, type: "file", base64: "", mime: "text/plain", name: ChatMessageRecord.wholeName, byteSize: $0)]
        }
        let text = message.text.isEmpty ? message.handed ?? "" : message.text
        return BridgeMessage(id: message.id, sender: message.sender, timestamp: message.timestamp,
                             text: ZoneThing.start(of: text) + (words == nil ? "" : ChatMessageRecord.TextExtent.excerpt.suffix), handed: nil,
                             sessionID: message.sessionID, correlationID: message.correlationID,
                             metadata: message.metadata?.filter { $0.value.utf8.count <= 1024 }, attachments: attachments + (whole ?? []),
                             signature: nil)
    }

    private static func withoutBytes(_ message: BridgeMessage) -> BridgeMessage {
        message.carrying(message.attachments?.map { attachment in
            var reference = attachment
            reference.base64 = ""
            return reference
        })
    }
}
