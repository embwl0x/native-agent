import CryptoKit
import AVFoundation
import CoreGraphics
import CoreLocation
import Foundation
import NativeAgentShared
import Observation
import PhotosUI
import SwiftUI
import UIKit
// Blueprint: | `PhoneRequests.swift` | Signed phone requests: kept until answered, their device effects and the results sent back; a change belongs to the open session that read it |

@MainActor
@Observable
final class PhoneRequests: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = PhoneRequests()
    @ObservationIgnored private var session = UUID().uuidString
    var openSession: String? { UIApplication.shared.applicationState == .background ? nil : session }

    @objc private func endSession() {
        session = UUID().uuidString
        Task { await resume() }
    }

    private(set) var active: (request: PhoneRequest, presentsSheet: Bool)?
    var presented: PhoneRequest? {
        guard let active, active.presentsSheet else { return nil }
        let request = active.request
        if request.kind.isSettings, !interrupted.contains(request.id),
           admittingExecution.contains(request.id) || records.first(where: { $0.request.id == request.id })?.executing == true { return nil }
        return request
    }
    var errorMessage: String?
    enum Permission: String {
        case camera = "Camera"
        case location = "Location"
    }
    var denied: Permission?

    func refreshPermission() {
        switch denied {
        case .camera:
            if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { denied = nil }
        case .location:
            let status = CLLocationManager().authorizationStatus
            if status == .authorizedAlways || status == .authorizedWhenInUse { denied = nil }
        case nil: break
        }
    }
    var opened: PhoneRequest?
    var troubles: [String: String] = [:]
    var answering: Set<String> = []
    @ObservationIgnored var visibleAskID: String?
    struct Record: Codable, Sendable {
        var request: PhoneRequest
        var pairing: String
        var executing = false
        var result: PhoneRequestResult?
        var attachments: [MultimodalAttachment] = []
        var envelope: BridgeMessage?
    }
    var records: [Record] = [] { didSet { stateRevision = UUID() } }
    struct Replay: Codable, Sendable {
        let id: String
        let state: PhoneRequestResult.Status
    }
    private struct History: Codable, Sendable {
        var pending: [Record]
        var replay: [Replay]
    }
    var replay: [Replay] = [] { didSet { stateRevision = UUID() } }
    @ObservationIgnored private var stateRevision = UUID()
    private let storage = MobileLocalStorage()
    @ObservationIgnored private var checkpointTask: Task<Bool, Error>?
    private var admittingExecution: Set<String> = []
    @ObservationIgnored private var loadTask: Task<History, Error>?
    @ObservationIgnored private var loaded = false
    private var interrupted: Set<String> = []
    @ObservationIgnored private var publishing = false
    @ObservationIgnored private var connectivity: NotificationCenter.ObservationToken?
    @ObservationIgnored private var recoveryQueued = false
    private struct Locating {
        let manager: CLLocationManager
        var asksWhere = false
    }
    private var locating: [String: Locating] = [:]
    private let file = URL.applicationSupportDirectory.appendingPathComponent("phone-requests.json")

    override private init() {
        super.init()
        connectivity = NetworkPathObserver.shared.onConnection { [weak self] _ in
            self?.syncDidSucceed()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(endSession),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    private func load() async throws {
        guard !loaded else { return }
        let file = file
        if loadTask == nil {
            loadTask = Task.detached(priority: .utility) {
                do { return try JSONDecoder().decode(History.self, from: Data(contentsOf: file)) }
                catch CocoaError.fileReadNoSuchFile { return History(pending: [], replay: []) }
            }
        }
        guard let loadTask else { return }
        do {
            let history = try await loadTask.value
            guard !loaded else { return }
            records = history.pending; replay = history.replay
            interrupted = Set(history.pending.filter { $0.executing && $0.result == nil }.map { $0.request.id })
            loaded = true
            self.loadTask = nil
        } catch { self.loadTask = nil; throw error }
    }

    @discardableResult
    private func save(starting execution: Record? = nil) async throws -> Bool {
        let previous = checkpointTask
        let checkpoint = Task {
            _ = await previous?.result
            var pending = records
            if let execution {
                guard active?.request.id == execution.request.id,
                      execution.pairing == AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests),
                      let index = executionIndex(for: execution) else { return false }
                pending[index].executing = true
            }
            try await storage.checkpoint(History(pending: pending, replay: replay), to: file)
            if let execution {
                guard let index = executionIndex(for: execution) else { return false }
                records[index].executing = true
            }
            return true
        }
        checkpointTask = checkpoint
        return try await checkpoint.value
    }

    private func executionIndex(for execution: Record) -> Int? {
        records.firstIndex {
            $0.request.id == execution.request.id && $0.pairing == execution.pairing && $0.result == nil && !$0.executing
        }
    }

    func remember(_ record: Record, state: PhoneRequestResult.Status) {
        replay.append(Replay(id: record.request.id, state: state))
    }

    private func retireOtherPairings(pairing: String) {
        let obsolete = records.filter { $0.pairing != pairing }
        guard !obsolete.isEmpty else { return }
        for record in obsolete { remember(record, state: .cancelled) }
        let ids = Set(obsolete.map { $0.request.id })
        records.removeAll { ids.contains($0.request.id) }
        if let active, ids.contains(active.request.id) { clearActive() }
        for record in obsolete where record.request.staysUntilAnswered { closeAsk(record.request.id) }
    }

    func accept(_ message: BridgeMessage, secret: Data) async -> Bool {
        var validRequest = false
        do {
            let request = try await Task.detached(priority: .utility) {
                try JSONDecoder().decode(PhoneRequest.self, from: Data(message.text.utf8))
            }.value
            guard request.id == message.id, PhoneLocalSettings.validate(request),
                  !request.kind.isSettings || !request.staysUntilAnswered,
                  let pairing = AgentNameCache.fingerprint(secret) else {
                ModuleLog(category: "PhoneRequest")("[PhoneRequest] Dropping invalid request %@", message.id)
                return true
            }
            validRequest = true
            if let devices = request.devices {
                let key = try await PhoneSigningIdentity.shared.key()
                guard devices.contains(DeviceApprovalSignature.deviceID(publicKey: key.publicKey.rawRepresentation)) else { return true }
            }
            try await load()
            guard pairing == AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) else { return false }
            retireOtherPairings(pairing: pairing)
            if request.kind == .withdraw, let ask = request.params["request"] {
                takeBack(ask)
                try await save()
                return true
            }
            let answered = replay.contains { $0.id == request.id }
            if answered || records.contains(where: { $0.request.id == request.id }) {
                try await save()
                if answered { return true }
            } else {
                records.append(Record(request: request, pairing: pairing))
                do { try await save() } catch { records.removeAll { $0.request.id == request.id }; throw error }
            }
            Task { await self.resume() }
            return true
        } catch {
            errorMessage = "Could not accept phone request: \(error.localizedDescription)"
            ModuleLog(category: "PhoneRequest")("[PhoneRequest] Could not accept request %@: %@", message.id, error.localizedDescription)
            return !validRequest
        }
    }

    func resume() async {
        do {
            try await load()
            guard let pairing = AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) else { return }
            let previous = records
            let previousReplay = replay
            retireOtherPairings(pairing: pairing)
            if previous.count != records.count {
                let revision = stateRevision
                do { try await save() } catch {
                    if stateRevision == revision { records = previous; replay = previousReplay }
                    throw error
                }
            }
            if let active, records.first(where: { $0.request.id == active.request.id })?.result != nil { clearActive() }
            if let stale = records.first(where: {
                let request = $0.request
                return $0.result == nil && (!$0.executing || interrupted.contains(request.id)) && request.kind.isSettings
                    && (request.session.map { $0 != openSession } ?? (request.kind == .settingsWrite))
            }) {
                await complete(stale.request.id, status: .failed, message: "That session ended. Read the setting again.")
                return
            }
            if active == nil, UIApplication.shared.applicationState == .active,
               let record = records.first(where: { $0.result == nil && $0.pairing == pairing && !$0.request.staysUntilAnswered }) {
                if interrupted.contains(record.request.id) {
                    active = (record.request, true)
                    errorMessage = "The app closed while handling a request. Not sure it finished; cancel it to clear the request."
                    return
                }
                if !record.request.kind.isSettings && record.request.expiresAt <= Date() {
                    await complete(record.request.id, status: .failed, message: "Request expired.")
                    return
                }
                let approval: Bool
                do { approval = try await PhoneLocalSettings.needsApproval(record.request) }
                catch {
                    await complete(record.request.id, status: .failed, message: error.localizedDescription)
                    return
                }
                guard active == nil, records.contains(where: { $0.request.id == record.request.id && $0.result == nil }) else { return }
                let automatic = record.request.kind.isSettings && !approval
                active = (record.request, !automatic)
                if automatic {
                    await applySetting(record.request)
                    if active?.request.id == record.request.id,
                       records.contains(where: { $0.request.id == record.request.id && !$0.executing && $0.result == nil }) {
                        clearActive()
                    }
                    return
                }
            }
            await publishResults(pairing: pairing)
        } catch { errorMessage = "Phone request storage unavailable: \(error.localizedDescription)" }
    }

    func syncDidSucceed() {
        guard !publishing, !recoveryQueued, !loaded || !records.isEmpty else { return }
        recoveryQueued = true
        Task {
            defer { self.recoveryQueued = false }
            await self.resume()
        }
    }

    private func publishResults(pairing: String) async {
        guard !publishing else { return }
        publishing = true
        defer { publishing = false }
        var tried: Set<String> = []
        while let pending = records.first(where: { $0.pairing == pairing && $0.result != nil && !tried.contains($0.request.id) }) {
            let id = pending.request.id
            tried.insert(id)
            guard AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) == pairing else { return }
            do {
                let key = try await PhoneSigningIdentity.shared.key()
                let device = DeviceApprovalSignature.deviceID(publicKey: key.publicKey.rawRepresentation)
                guard let index = records.firstIndex(where: { $0.request.id == id && $0.pairing == pairing }),
                      let result = records[index].result else { continue }
                _ = try await iCloudBridge.shared.sendChatMessage(
                    id: records[index].envelope?.id ?? "phone-result-\(result.requestID)-\(device)",
                    text: String(decoding: try JSONEncoder().encode(result), as: UTF8.self),
                    correlationID: result.requestID,
                    metadata: ["kind": PhoneRequestResult.messageKind, "device": device],
                    attachments: records[index].attachments,
                    preparedMessage: records[index].envelope, expectedPairing: pairing,
                    onPrepared: { message in
                        guard let index = self.records.firstIndex(where: { $0.request.id == id }) else {
                            throw CancellationError()
                        }
                        self.records[index].envelope = message
                        self.records[index].attachments = []
                        self.records[index].result = PhoneRequestResult(requestID: id, status: result.status)
                        try await self.save()
                    })
                guard let index = records.firstIndex(where: { $0.request.id == id }) else { continue }
                remember(records.remove(at: index), state: result.status)
                try await save()
            } catch { errorMessage = "Phone result is waiting to sync: \(error.localizedDescription)" }
        }
    }

    func complete(_ id: String, status: PhoneRequestResult.Status, values: [String: String] = [:],
                  message: String? = nil, attachments: [MultimodalAttachment] = [], previous: MobileAppSetting? = nil) async {
        guard let index = records.firstIndex(where: { $0.request.id == id }), records[index].result == nil else { return }
        var answer = PhoneRequestResult(requestID: id, status: status, values: values, message: message)
        answer.previous = previous
        if records[index].request.kind.isSettings { answer.session = records[index].request.session }
        records[index].result = answer
        records[index].attachments = attachments
        stopLocating(id)
        do { try await save() } catch {
            errorMessage = "Could not save phone result: \(error.localizedDescription)"
            return
        }
        if active?.request.id == id { clearActive() }
        if records.contains(where: { $0.request.id == id && $0.request.staysUntilAnswered }) { closeAsk(id) }
        interrupted.remove(id)
        await resume()
    }

    func isInterrupted(_ request: PhoneRequest) -> Bool { interrupted.contains(request.id) }

    private func clearActive() {
        if let active { stopLocating(active.request.id) }
        active = nil
    }

    func isLocating(_ request: PhoneRequest) -> Bool { locating[request.id] != nil }

    func stopLocating(_ id: String) {
        guard let ended = locating.removeValue(forKey: id) else { return }
        ended.manager.stopUpdatingLocation()
        ended.manager.delegate = nil
    }

    private func locatingRequest(_ manager: CLLocationManager) -> String? { locating.first { $0.value.manager === manager }?.key }

    func begin(_ request: PhoneRequest) async -> Bool {
        if request.staysUntilAnswered { return isHeld(request) }
        guard active?.request.id == request.id,
              let record = records.first(where: { $0.request.id == request.id }),
              record.pairing == AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests),
              record.result == nil, !record.executing, admittingExecution.insert(request.id).inserted else { return false }
        defer { admittingExecution.remove(request.id) }
        do {
            guard try await save(starting: record) else { return false }
            return active?.request.id == request.id
                && record.pairing == AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests)
                && records.contains { $0.request.id == request.id && $0.pairing == record.pairing && $0.result == nil && $0.executing }
        } catch {
            errorMessage = "Could not save phone request: \(error.localizedDescription)"
            return false
        }
    }

    func locate(_ request: PhoneRequest) async {
        guard !isLocating(request), await begin(request), !isLocating(request) else { return }
        let manager = CLLocationManager()
        locating[request.id] = Locating(manager: manager)
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        default: locationManagerDidChangeAuthorization(manager)
        }
    }

    func applySetting(_ request: PhoneRequest, approved: Bool = false) async {
        guard request.kind.isSettings,
              let accepted = records.first(where: { $0.request.id == request.id }),
              await begin(request) else { return }
        do {
            let acceptedPairing = accepted.pairing
            let reply = try await PhoneLocalSettings.perform(request, approved: approved, pairing: acceptedPairing) { [weak self] in
                self?.settingAuthorization(requestID: request.id, pairing: acceptedPairing) == true
            }
            await complete(request.id, status: .completed, values: reply.values, previous: reply.previous)
        } catch {
            await complete(request.id, status: .failed, message: error.localizedDescription)
        }
    }

    private func settingAuthorization(requestID: String, pairing: String) -> Bool {
        if let record = records.first(where: { $0.request.id == requestID }) {
            guard record.pairing == pairing else { return false }
            if let result = record.result { return result.status == .completed }
            return record.executing
        }
        return replay.contains { $0.id == requestID && $0.state == .completed }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard let id = locatingRequest(manager) else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard locating[id]?.asksWhere == false else { return }
            locating[id]?.asksWhere = true
            manager.requestLocation()
        case .denied, .restricted:
            denied = .location
            stopLocating(id)
            Task { await complete(id, status: .denied, message: "Location permission is off on this \(PhoneDevice.name).") }
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let id = locatingRequest(manager) else { return }
        guard let location = locations.last, location.horizontalAccuracy >= 0,
              abs(location.timestamp.timeIntervalSinceNow) < 60 else {
            Task { await notLocated(id, "I couldn't get where you are just now. Try sharing it again.") }
            return
        }
        Task { await complete(id, status: .completed, values: [
            "latitude": String(location.coordinate.latitude), "longitude": String(location.coordinate.longitude),
            "accuracy_meters": String(location.horizontalAccuracy),
            "timestamp": NativeTimestampFormat.plainZulu(location.timestamp)
        ]) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard let id = locatingRequest(manager) else { return }
        Task { await notLocated(id, "I couldn't get where you are: \(error.localizedDescription)") }
    }

    private func notLocated(_ id: String, _ reason: String) async {
        guard let request = records.first(where: { $0.request.id == id })?.request else { return }
        await couldNot(request, reason)
    }

    func picked(_ item: PhotosPickerItem, request: PhoneRequest) async {
        guard await begin(request) else { return }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw DeviceSyncError.underlying(message: "The selected photo could not be read.")
            }
            await finishPhoto(.data(data), request: request)
        } catch { await couldNot(request, error.localizedDescription) }
    }

    func openCamera(_ request: PhoneRequest) async -> Bool {
        guard await begin(request) else { return false }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            await complete(request.id, status: .failed, message: "This device has no available camera.")
            return false
        }
        let allowed = await PhoneCamera.allowed()
        guard allowed else {
            denied = .camera
            await complete(request.id, status: .denied, message: "Camera permission is off on this \(PhoneDevice.name).")
            return false
        }
        return isHeld(request)
    }

    enum PhotoSource: Sendable {
        case data(Data)
        case image(UIImage)
    }

    func finishPhoto(_ photo: PhotoSource, request: PhoneRequest) async {
        do {
            let attachment = try await Task.detached(priority: .userInitiated) {
                let jpeg: Data
                switch photo {
                case .data(let data):
                    jpeg = try MobileChatAttachmentPreparation.picture(data, forRequest: true)
                case .image(let captured):
                    guard let thumbnail = captured.preparingThumbnail(of: CGSize(width: 1280, height: 1280)),
                          let bytes = thumbnail.jpegData(compressionQuality: 0.7) else {
                        throw DeviceSyncError.underlying(message: "The captured photo could not be read.")
                    }
                    jpeg = bytes
                }
                guard jpeg.count <= 450_000 else {
                    throw DeviceSyncError.payloadTooLarge(actualBytes: jpeg.count, maximumBytes: 450_000)
                }
                return MultimodalAttachment(
                    type: "image", base64: jpeg.base64EncodedString(), mime: "image/jpeg", name: "phone-photo.jpg", byteSize: jpeg.count)
            }.value
            await complete(request.id, status: .completed, attachments: [attachment])
        } catch { await couldNot(request, error.localizedDescription) }
    }
}
