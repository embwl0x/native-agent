import CoreFoundation
import CoreGraphics
import AVFoundation
import CoreLocation
import Foundation
import ImageIO
import NativeAgentShared
import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
// Blueprint: | `PhoneRequests.swift` | Signed phone request lifecycle, persistence and device effects |

@MainActor
@Observable
final class PhoneRequests: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = PhoneRequests()
    private var active: (request: PhoneRequest, presentsSheet: Bool)?
    var presented: PhoneRequest? {
        guard let active, active.presentsSheet else { return nil }
        let request = active.request
        if request.kind.isSettings, !interrupted.contains(request.id),
           admittingExecution.contains(request.id) || records.first(where: { $0.request.id == request.id })?.executing == true { return nil }
        return request
    }
    var errorMessage: String?
    private struct Record: Codable, Sendable {
        var request: PhoneRequest
        var pairing: String
        var executing = false
        var result: PhoneRequestResult?
        var attachments: [MultimodalAttachment] = []
        var envelope: BridgeMessage?
    }
    private var records: [Record] = [] { didSet { stateRevision = UUID() } }
    private struct Replay: Codable, Sendable {
        let id: String
        let state: PhoneRequestResult.Status
    }
    private struct History: Codable, Sendable {
        var pending: [Record]
        var replay: [Replay]
    }
    @ObservationIgnored private var replay: [Replay] = [] { didSet { stateRevision = UUID() } }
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
    @ObservationIgnored private var locationManager: CLLocationManager?
    @ObservationIgnored private var locationRequestID: String?
    @ObservationIgnored private var locationStarted = false
    private let file = URL.applicationSupportDirectory.appendingPathComponent("phone-requests.json")

    override private init() {
        super.init()
        connectivity = NetworkPathObserver.shared.onRestoration { [weak self] in
            self?.syncDidSucceed()
        }
    }

    private func load() async throws {
        guard !loaded else { return }
        let file = file
        if loadTask == nil {
            loadTask = Task.detached(priority: .utility) {
                guard FileManager.default.fileExists(atPath: file.path) else { return History(pending: [], replay: []) }
                return try JSONDecoder().decode(History.self, from: Data(contentsOf: file))
            }
        }
        guard let loadTask else { return }
        do {
            let history = try await loadTask.value
            guard !loaded else { return }
            records = history.pending; replay = Array(history.replay.suffix(256))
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

    private func remember(_ record: Record, state: PhoneRequestResult.Status) {
        replay = Array((replay + [Replay(id: record.request.id, state: state)]).suffix(256))
    }

    private func retireOtherPairings(pairing: String) {
        let obsolete = records.filter { $0.pairing != pairing }
        for record in obsolete { remember(record, state: .cancelled) }
        let ids = Set(obsolete.map { $0.request.id })
        records.removeAll { ids.contains($0.request.id) }
        if let active, ids.contains(active.request.id) { clearActive() }
    }

    func accept(_ message: BridgeMessage, secret: Data) async -> Bool {
        var validRequest = false
        do {
            let request = try await Task.detached(priority: .utility) {
                try JSONDecoder().decode(PhoneRequest.self, from: Data(message.text.utf8))
            }.value
            guard request.id == message.id, PhoneLocalSettings.validate(request),
                  request.expiresAt.timeIntervalSince(message.timestamp) <= 125,
                  request.expiresAt > message.timestamp,
                  let pairing = AgentNameCache.fingerprint(secret) else {
                ModuleLog(category: "PhoneRequest")("[PhoneRequest] Dropping invalid request %@", message.id)
                return true
            }
            validRequest = true
            try await load()
            retireOtherPairings(pairing: pairing)
            try await save()
            if replay.contains(where: { $0.id == request.id }) { return true }
            if !records.contains(where: { $0.request.id == request.id }) {
                guard records.count < 128 else { throw DeviceSyncError.underlying(message: "Phone request history is full.") }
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
            let changed = previous.map(\.request.id) != records.map(\.request.id)
                || previousReplay.map(\.id) != replay.map(\.id)
            if changed {
                let revision = stateRevision
                do { try await save() } catch {
                    if stateRevision == revision { records = previous; replay = previousReplay }
                    throw error
                }
            }
            if let active, records.first(where: { $0.request.id == active.request.id })?.result != nil { clearActive() }
            if active == nil, UIApplication.shared.applicationState == .active,
               let record = records.first(where: { $0.result == nil && $0.pairing == pairing }) {
                if interrupted.contains(record.request.id) {
                    active = (record.request, true)
                    errorMessage = "The app closed while handling a request. Not sure it finished; cancel it to clear the request."
                    return
                }
                if record.request.expiresAt <= Date() {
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
        let ids = records.filter {
            $0.pairing == pairing && $0.result != nil
        }.prefix(8).map { $0.request.id }
        for id in ids {
            guard AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) == pairing else { return }
            guard let index = records.firstIndex(where: { $0.request.id == id }) else { continue }
            guard let result = records[index].result else { continue }
            do {
                _ = try await iCloudBridge.shared.sendChatMessage(
                    id: "phone-result-\(result.requestID)",
                    text: String(decoding: try JSONEncoder().encode(result), as: UTF8.self),
                    correlationID: result.requestID,
                    metadata: ["kind": PhoneRequestResult.messageKind],
                    attachments: records[index].attachments,
                    preparedMessage: records[index].envelope,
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
                  message: String? = nil, attachments: [MultimodalAttachment] = []) async {
        guard let index = records.firstIndex(where: { $0.request.id == id }), records[index].result == nil else { return }
        records[index].result = PhoneRequestResult(requestID: id, status: status, values: values, message: message)
        records[index].attachments = attachments
        do { try await save() } catch {
            errorMessage = "Could not save phone result: \(error.localizedDescription)"
            return
        }
        if active?.request.id == id { clearActive() }
        interrupted.remove(id)
        await resume()
    }

    func isInterrupted(_ request: PhoneRequest) -> Bool { interrupted.contains(request.id) }

    private func clearActive() {
        locationManager?.stopUpdatingLocation()
        locationManager?.delegate = nil
        locationManager = nil
        locationRequestID = nil
        locationStarted = false
        active = nil
    }

    func begin(_ request: PhoneRequest) async -> Bool {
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

    func locate(_ request: PhoneRequest) async -> Bool {
        guard await begin(request) else { return false }
        locationRequestID = request.id
        let manager = CLLocationManager()
        locationManager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        default: locationManagerDidChangeAuthorization(manager)
        }
        return true
    }

    func applySetting(_ request: PhoneRequest, approved: Bool = false) async {
        guard request.kind.isSettings,
              let accepted = records.first(where: { $0.request.id == request.id }),
              await begin(request) else { return }
        do {
            let acceptedPairing = accepted.pairing
            let values = try await PhoneLocalSettings.perform(request, approved: approved, pairing: acceptedPairing) { [weak self] in
                self?.settingAuthorization(requestID: request.id, pairing: acceptedPairing) == true
            }
            await complete(request.id, status: .completed, values: values)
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
        guard manager === locationManager, let id = locationRequestID else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard !locationStarted else { return }
            locationStarted = true
            manager.requestLocation()
        case .denied, .restricted: Task { await complete(id, status: .denied, message: "Location permission is off on this phone.") }
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === locationManager, let id = locationRequestID else { return }
        guard let location = locations.last, location.horizontalAccuracy >= 0,
              abs(location.timestamp.timeIntervalSinceNow) < 60 else {
            Task { await complete(id, status: .failed, message: "A current location was unavailable. Try sharing location again.") }
            return
        }
        Task { await complete(id, status: .completed, values: [
            "latitude": String(location.coordinate.latitude), "longitude": String(location.coordinate.longitude),
            "accuracy_meters": String(location.horizontalAccuracy),
            "timestamp": NativeTimestampFormat.plainZulu(location.timestamp)
        ]) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === locationManager, let id = locationRequestID else { return }
        Task { await complete(id, status: .failed, message: error.localizedDescription) }
    }

    func picked(_ item: PhotosPickerItem, request: PhoneRequest) async {
        guard await begin(request) else { return }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw DeviceSyncError.underlying(message: "The selected photo could not be read.")
            }
            await finishPhoto(.data(data), request: request)
        } catch { await complete(request.id, status: .failed, message: error.localizedDescription) }
    }

    func openCamera(_ request: PhoneRequest) async -> Bool {
        guard await begin(request) else { return false }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            await complete(request.id, status: .failed, message: "This device has no available camera.")
            return false
        }
        let allowed = await AVCaptureDevice.requestAccess(for: .video)
        guard allowed else {
            await complete(request.id, status: .denied, message: "Camera permission is off on this phone.")
            return false
        }
        return active?.request.id == request.id
    }

    enum PhotoSource: Sendable {
        case data(Data)
        case image(UIImage)
    }

    func finishPhoto(_ photo: PhotoSource, request: PhoneRequest) async {
        do {
            let attachment = try await Task.detached(priority: .userInitiated) {
                let image: UIImage
                switch photo {
                case .data(let data):
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                          let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: 1280
                          ] as CFDictionary) else {
                        throw DeviceSyncError.underlying(message: "The selected photo could not be read.")
                    }
                    image = UIImage(cgImage: thumbnail)
                case .image(let captured):
                    guard let thumbnail = captured.preparingThumbnail(of: CGSize(width: 1280, height: 1280)) else {
                        throw DeviceSyncError.underlying(message: "The captured photo could not be read.")
                    }
                    image = thumbnail
                }
                guard let jpeg = image.jpegData(compressionQuality: 0.7) else {
                    throw DeviceSyncError.underlying(message: "The selected photo could not be read.")
                }
                guard jpeg.count <= 450_000 else {
                    throw DeviceSyncError.payloadTooLarge(actualBytes: jpeg.count, maximumBytes: 450_000)
                }
                return MultimodalAttachment(
                    type: "image", base64: jpeg.base64EncodedString(), mime: "image/jpeg", name: "phone-photo.jpg", byteSize: jpeg.count)
            }.value
            await complete(request.id, status: .completed, attachments: [attachment])
        } catch { await complete(request.id, status: .failed, message: error.localizedDescription) }
    }
}
