import DeskCore
import Foundation
import GRDB
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Requests.swift` | The Mac's requests of the phone, one Asked row per ID holding its pairing, return address, signed letter until pickup and first answer through delivery |

extension ZoneHand {
    struct Request: Codable, Sendable, Equatable {
        let id: String
        let zone: String
        var devices: [String: String]
        let kind: PhoneRequest.Kind
        let turn: String?
        let session: String?
        let sources: [String]?
        let elevated: [String]?
        let access: ICloudChatFileAccessPolicy.Ceiling?
        var letter: BridgeMessage?
        var taken: Set<String> = []
        var clearing: Set<String> = []
        var photo: String?
        var withdrawals: [String: BridgeMessage]?

        mutating func clearLetter() {
            if let letter { clearing.insert(ZoneName.letter(letter.id)) }
            letter = nil
            taken = []
        }

        mutating func address(_ request: PhoneRequest, secret: Data) throws {
            letter = try Self.signed(request, to: devices.keys.sorted(), secret: secret)
        }

        static func signed(_ request: PhoneRequest, to devices: [String], secret: Data) throws -> BridgeMessage {
            var addressed = request
            let sent = Date()
            addressed.address(devices, at: sent)
            let text = TurnSecretRedactor.redactText(try Asked.text(addressed))
            return try BridgeMessage.make(id: request.id, sender: "mac", text: text,
                metadata: ["kind": PhoneRequest.messageKind], timestamp: sent).signed(with: secret)
        }

        func save(_ store: Asked, state: String, answer: String? = nil) throws {
            let open = state == "waiting" || state == "returning" || letter != nil || withdrawals?.isEmpty == false || !clearing.isEmpty
            try store.save(.phoneRequest, .init(key: id, state: state, at: Date(), open: open,
                ages: !open, facts: try Asked.text(self), answer: answer))
        }
    }

    static func requestLetter(_ thing: ZoneThing) -> Bool {
        thing.kind == .letter && thing.pen == .agent && (try? thing.read(BridgeMessage.self))?.metadata?["kind"] == PhoneRequest.messageKind
    }

    func pairedDevices() throws -> [String: String] {
        let phones = try PairedPhoneAuthority.read(at: sync.dataRoot.appendingPathComponent("paired_phones.json"))
        return Dictionary(uniqueKeysWithValues: phones.filter { $0.status == .paired && !$0.confirmationOwed }.map { ($0.id, $0.acceptance ?? "") })
    }

    func issue(_ request: PhoneRequest, turn: Turn?, basedOn readID: String?) async throws {
        guard let road = try await currentRoad() else { throw await sync.bridge.zoneRefusal }
        if let id = request.params["request"], try Asked.at(sync.dataRoot).row(.phoneRequest, id) == nil {
            try await importRequests(road)
        }
        try Task.checkCancellation()
        let devices = try pairedDevices()
        guard let device = devices.keys.first else { throw DeviceSyncError.notConfigured }
        let store = Asked.at(sync.dataRoot)
        var record: Request
        if request.kind == .withdraw, let id = request.params["request"] {
            guard let row = try store.row(.phoneRequest, id) else {
                throw DeviceSyncError.underlying(message: "I have no record of that ask.")
            }
            record = try Asked.value(row.facts)
            guard record.zone == road.zone, record.kind.isAsk, row.state != "removed" else { throw DeviceSyncError.conflict }
            guard row.state == "waiting" else {
                if row.state == "withdrawn" { return }
                throw DeviceSyncError.underlying(message: "That ask already has an answer.")
            }
            guard record.devices.contains(where: { devices[$0.key] == $0.value }) else { throw DeviceSyncError.notConfigured }
            record.clearLetter()
            try record.address(request, secret: road.secret)
            try record.save(store, state: "withdrawn")
        } else {
            var request = request
            if request.kind.isSettings {
                guard devices.count == 1, sync.phonesLooking.isLooking(device) else {
                    throw DeviceSyncError.underlying(message: "I need one paired phone with NativeAgent open to read or change its settings.")
                }
                let session = sync.phonesLooking.openSession(device)
                if request.kind == .settingsRead { request.session = session }
                else {
                    guard let readID, let row = try store.row(.phoneRequest, readID), row.state == "answered",
                          let answer = row.answer, !answer.isEmpty else { throw DeviceSyncError.conflict }
                    let read: Request = try Asked.value(row.facts)
                    let result: PhoneRequestResult = try Asked.value(answer)
                    guard read.kind == .settingsRead, read.zone == road.zone, read.devices == devices,
                          result.status == .completed, result.session == request.session, session == request.session,
                          let value = result.values["setting"] else {
                        throw DeviceSyncError.underlying(message: "That session ended. Read the setting again.")
                    }
                    let previous: MobileAppSetting = try Asked.value(value)
                    guard previous.id == request.params["id"], previous.value == request.expected, previous.writable else {
                        throw DeviceSyncError.conflict
                    }
                }
            }
            guard try store.row(.phoneRequest, request.id) == nil else { throw DeviceSyncError.conflict }
            let carried = turn.map { PeerDataTaint.carried(turn: $0) }
            let sources = turn.map { Set((carried?.sources ?? []) + $0.steeringStamp()).sorted() }
            record = Request(id: request.id, zone: road.zone, devices: devices, kind: request.kind, turn: turn?.id,
                session: turn?.session, sources: sources, elevated: carried?.elevated, access: turn?.fileAccessCeiling)
            try record.address(request, secret: road.secret)
            try record.save(store, state: "waiting")
        }
        if let letter = record.letter { try await sendLetter(letter, for: record.id, road) }
    }

    private func sendLetter(_ letter: BridgeMessage, for request: String, _ road: Road) async throws {
        guard sendingRequests.insert(letter.id).inserted else { return }
        defer {
            sendingRequests.remove(letter.id)
            requestsChanged = true
        }
        let operation = "message " + letter.id
        do {
            try await carry(letter)
            await sync.bridge.recordSendResult(operation: operation)
            guard await iCloudBridge.appendChatDeliveryReceipt(letter, direction: "mac_to_ios", transport: "cloudkit",
                status: .acceptedByTransport, secret: road.secret, dataRoot: sync.dataRoot) else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            await sync.bridge.recordSendResult(operation: operation, error: error)
            throw DeviceSyncSendOutcomeUnknown(message: "Phone request \(request) is unconfirmed. Its answer still comes back. Do not repeat it.", cause: error as? DeviceSyncError)
        }
    }

    func importRequests(_ road: Road) async throws {
        guard !importedRequests else { return }
        let store = Asked.at(sync.dataRoot)
        let read = try await TurnTracePersistLane(dataRootOverride: sync.dataRoot).events(.init(kinds: ["phone.request.issued"]))
        guard !read.events.isEmpty else {
            if read.unreadable == 0 { importedRequests = true }
            return
        }
        let devices = try pairedDevices()
        for event in read.events {
            guard let fields = event.payload.objectValue, let id = fields["request_id"]?.stringValue, UUID(uuidString: id) != nil,
                  let kind = fields["request_kind"]?.stringValue.flatMap(PhoneRequest.Kind.init(rawValue:)), kind.isAsk,
                  try store.row(.phoneRequest, id) == nil else { continue }
            let steer = try? PeerDataTaint.steer(in: fields["steer"])
            var record = Request(id: id, zone: road.zone, devices: devices, kind: kind, turn: event.turnId,
                session: event.sessionId.trimmedNonEmpty, sources: steer?.sources, elevated: steer?.elevated, access: nil)
            let name = ZoneName.letter(id)
            if let saved = try road.store.thing(name), Self.requestLetter(saved), saved.isSealed(with: road.secret) {
                record.letter = try saved.read(BridgeMessage.self)
            }
            let returned = try await ExperienceStore.at(sync.dataRoot).experience(Happening.id(once: "phone:request:" + id))
            guard try store.row(.phoneRequest, id) == nil else { continue }
            if returned != nil { record.clearLetter() }
            try record.save(store, state: returned == nil ? "waiting" : "answered")
        }
        importedRequests = read.unreadable == 0
    }

    func reconcileRequests(_ road: Road) async throws {
        do { try await importRequests(road) }
        catch { nativeLog("[PhoneRequest] earlier asks could not be read: %@", error.localizedDescription) }
        let store = Asked.at(sync.dataRoot)
        let open = try store.rows([.phoneRequest], where: "open", answers: false)
        guard !open.isEmpty else { return }
        let devices = try pairedDevices()
        let words = try road.store.things(.device, pen: .user).compactMap { thing -> ZoneDevice? in
            guard thing.isSealed(with: road.secret) else { return nil }
            return try? thing.read(ZoneDevice.self)
        }
        for entry in open {
            guard self.road === road, isRunning else { return }
            do {
                guard let row = try store.row(.phoneRequest, entry.row.key), row.open else { continue }
                var record: Request = try Asked.value(row.facts)
                let original = record
                let id = record.id
                if row.state == "returning" {
                    guard let answer = row.answer else { throw DeviceSyncError.conflict }
                    try await deliverAnswer(record, answer: answer)
                    continue
                }
                let left = record.devices.filter { devices[$0.key] == $0.value }
                var state = row.state
                if record.zone != road.zone {
                    record.clearLetter()
                    record.clearing.removeAll()
                    record.withdrawals = nil
                    if state != "answered" { state = "removed" }
                } else if left.isEmpty {
                    if state == "waiting" {
                        record.clearLetter()
                        if record.kind.isAsk, !record.devices.isEmpty {
                            try record.address(PhoneRequest(withdrawing: id), secret: road.secret)
                        }
                    }
                    if state != "answered" { state = "removed" }
                } else if state == "waiting", left.count != record.devices.count {
                    if record.kind.isAsk {
                        var withdrawals = record.withdrawals ?? [:]
                        for device in record.devices.keys where left[device] == nil {
                            withdrawals[device] = try Request.signed(PhoneRequest(withdrawing: id), to: [device], secret: road.secret)
                        }
                        record.withdrawals = withdrawals
                    }
                    record.devices = left
                }
                for (device, letter) in record.withdrawals ?? [:] {
                    let name = ZoneName.letter(letter.id)
                    if words.contains(where: { $0.id == device && $0.takenRequests?.contains(name) == true }) {
                        record.withdrawals?[device] = nil
                        record.clearing.insert(name)
                    }
                }
                if let letter = record.letter {
                    let name = ZoneName.letter(letter.id)
                    for word in words where word.takenRequests?.contains(name) == true { record.taken.insert(word.id) }
                    if record.taken.isSuperset(of: record.devices.keys) { record.clearLetter() }
                }
                if state != row.state || record != original {
                    try record.save(store, state: state, answer: row.answer)
                }
                if state == "removed", row.state != state { await sync.bridge.phoneRequests.retire(id) }
                var letters = Array((record.withdrawals ?? [:]).values)
                if let letter = record.letter { letters.append(letter) }
                for letter in letters where !sendingRequests.contains(letter.id) {
                    guard try road.store.thing(ZoneName.letter(letter.id)) == nil,
                          try await MacIntegrationPermissionStore(dataRoot: sync.dataRoot).allows(MacIntegrationID.notifyMobile, mode: .write),
                          self.road === road, let latest = try store.row(.phoneRequest, id) else { continue }
                    let saved: Request = try Asked.value(latest.facts)
                    guard saved.letter?.id == letter.id || saved.withdrawals?.values.contains(where: { $0.id == letter.id }) == true else { continue }
                    do { try await sendLetter(letter, for: id, road) }
                    catch {
                        requestsChanged = true
                        nativeLog("[PhoneRequest] %@ waits: %@", letter.id, error.localizedDescription)
                    }
                }
                guard record.letter == nil, !record.clearing.isEmpty,
                      !sendingRequests.contains(id) else { continue }
                let names = record.clearing
                for name in names {
                    do { try await road.transport.saveZone([], removing: [name], in: road.zone) }
                    catch ZoneFailure.gone {}
                    try road.store.remove([name])
                }
                guard let latest = try store.row(.phoneRequest, id) else { continue }
                var saved: Request = try Asked.value(latest.facts)
                saved.clearing.subtract(names)
                try saved.save(store, state: latest.state, answer: latest.answer)
            } catch {
                requestsChanged = true
                nativeLog("[PhoneRequest] %@ waits: %@", entry.row.key, error.localizedDescription)
            }
        }
    }
}
