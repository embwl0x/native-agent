import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Answers.swift` | A signed phone answer is saved with its request before either the waiting call or the asking conversation takes it. Both read the same checked photo. |

extension ZoneHand {
    func receiveAnswer(_ message: BridgeMessage) async throws {
        var result = try JSONDecoder().decode(PhoneRequestResult.self, from: Data(message.text.utf8))
        let id = result.requestID
        guard UUID(uuidString: id) != nil, id == message.correlationID else { throw DeviceSyncError.conflict }
        guard let road = try await currentRoad(), message.verifySignature(secret: road.secret) else { throw DeviceSyncError.unauthorized }
        let store = Asked.at(sync.dataRoot)
        if try store.row(.phoneRequest, id) == nil { try await importRequests(road) }
        guard let row = try store.row(.phoneRequest, id) else {
            try await Attention.postChecked(Happening(.world, subject: "phone:request:" + id, door: "phone",
                words: "The phone answered an unrecorded request: " + result.status.rawValue, once: "phone:request:" + id), dataRoot: sync.dataRoot)
            return
        }
        guard row.state == "waiting" || row.state == "withdrawn" else { return }
        var record: Request = try Asked.value(row.facts)
        let devices = try pairedDevices()
        let eligible = record.devices.filter { devices[$0.key] == $0.value }
        guard record.zone == road.zone, !eligible.isEmpty else { return }
        if let device = message.metadata?["device"], eligible[device] == nil { return }
        if result.status == .completed, record.kind == .capturePhoto || record.kind == .pickPhoto {
            if let data = Self.validPhoto(message) {
                let url = Self.photoURL(id, sync.dataRoot)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try DurableFiles.writeDataAtomicDurable(data, to: url)
                record.photo = SHA256Hex.of(data)
            } else {
                result = PhoneRequestResult(requestID: id, status: .failed, message: "I couldn't read the phone's photo.")
            }
        }
        if row.state == "waiting" {
            record.clearLetter()
            if record.kind.isAsk, record.devices.count > 1 {
                try record.address(PhoneRequest(withdrawing: id), secret: road.secret)
            }
        }
        let answer = try Asked.text(result)
        if record.kind.isSettings {
            try record.save(store, state: "answered", answer: answer)
            _ = await sync.bridge.phoneRequests.accept(result)
        } else {
            try record.save(store, state: "returning", answer: answer)
            try await deliverAnswer(record, answer: answer)
        }
        requestsChanged = true
        wake("read")
    }

    func deliverAnswer(_ record: Request, answer: String) async throws {
        let result: PhoneRequestResult = try Asked.value(answer)
        let root = sync.dataRoot
        if await !sync.bridge.phoneRequests.accept(result) {
            let subject = "phone:request:" + record.id
            var words = "Phone \(record.kind.rawValue): " + result.status.rawValue
            if let message = result.message { words += ". " + message }
            if record.photo != nil { words += " " + Self.photoURL(record.id, root).path }
            else if !result.values.isEmpty {
                words += " " + result.values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
            }
            let steered = record.sources?.isEmpty != true || record.elevated?.isEmpty != true
            try await Attention.postChecked(Happening(.returned, subject: subject, door: "phone", words: words, once: subject,
                route: record.session, peers: record.sources, elevated: record.elevated, settled: steered, cause: record.turn,
                taskAccess: record.access), dataRoot: root)
        }
        try record.save(Asked.at(root), state: "answered", answer: answer)
        requestsChanged = true
    }

    private static func validPhoto(_ message: BridgeMessage) -> Data? {
        guard let photo = message.attachments?.first, message.attachments?.count == 1,
              photo.type == "image", photo.mime == "image/jpeg", (1...450_000).contains(photo.byteSize),
              let data = Data(base64Encoded: photo.base64), data.count == photo.byteSize, data.starts(with: [0xff, 0xd8]),
              LocalToolImage.picture(data, within: PictureLimit()) != nil else { return nil }
        return data
    }

    static func photoURL(_ id: String, _ root: URL) -> URL {
        root.appendingPathComponent("generated/phone/\(id).jpg")
    }

    static func photo(_ id: String, root: URL) throws -> Data? {
        guard UUID(uuidString: id) != nil, let row = try Asked.at(root).row(.phoneRequest, id) else { return nil }
        let record: Request = try Asked.value(row.facts)
        guard let digest = record.photo else { return nil }
        let url = photoURL(id, root)
        let data = try Data(contentsOf: url)
        guard SHA256Hex.of(data) == digest else { throw DeviceSyncError.underlying(message: "The saved phone photo changed.") }
        return data
    }

    static func photos(_ moments: [Happening], root: URL) throws -> [MultimodalAttachment] {
        try moments.compactMap { moment in
            guard moment.kind == .returned, moment.door == "phone", moment.subject.hasPrefix("phone:request:"),
                  moment.subject == moment.once else { return nil }
            let id = String(moment.subject.dropFirst("phone:request:".count))
            guard let data = try photo(id, root: root) else { return nil }
            return MultimodalAttachment(id: id, type: "image", base64: data.base64EncodedString(), mime: "image/jpeg",
                name: "phone-photo.jpg", byteSize: data.count)
        }
    }
}
