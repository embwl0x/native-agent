import Observation
import CoreLocation
import Foundation
import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `PhonePlaces.swift` | Opt-in places and the letters of arriving and leaving; each is kept until the zone no longer holds it, which is the Mac having taken it |

@MainActor
@Observable
final class PhonePlaces: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = PhonePlaces()
    var settingControls: [PhoneLocalSetting] {
        let inventory = PhoneLocalSetting(id: "phone.places", label: "Saved \(PhoneDevice.name) places", type: "list", read: {
            try self.requireSettingsAvailable()
            return self.state.places.map { "\($0.id.lowercased()): \($0.name)" }.joined(separator: "\n")
        }, ownsChildSettings: true)
        return [inventory] + state.places.flatMap { place in
            [PhoneLocalSetting(id: "phone.places.\(place.id.lowercased()).enabled", label: "\(PhoneDevice.name) place: \(place.name)", type: "boolean",
                read: {
                    try self.requireSettingsAvailable()
                    guard let saved = self.state.places.first(where: { $0.id == place.id }) else {
                        throw PhoneLocalSetting.failure("This saved place is unavailable. Open \(PhoneDevice.name) NativeAgent Settings → Places.")
                    }
                    return saved.enabled ? "true" : "false"
                }, write: { value, authority in
                    let wanted = try PhoneLocalSetting.boolean(value)
                    if self.state.places.first(where: { $0.id == place.id })?.enabled == wanted { return }
                    await self.setEnabled(place.id, wanted, authority: authority)
                    guard self.state.places.first(where: { $0.id == place.id })?.enabled == wanted else {
                        throw PhoneLocalSetting.failure(self.errorMessage ?? "The saved place switch did not change.")
                    }
                }, approval: { value in
                    let wanted = try PhoneLocalSetting.boolean(value)
                    try self.requireSettingsAvailable()
                    guard let saved = self.state.places.first(where: { $0.id == place.id }) else {
                        throw PhoneLocalSetting.failure("The place is unavailable. Open \(PhoneDevice.name) NativeAgent Settings → Places and read phone.settings again.")
                    }
                    return wanted && !saved.enabled
                })]
        }
    }
    private func requireSettingsAvailable() throws {
        guard available else {
            throw PhoneLocalSetting.failure(errorMessage ?? "I can’t read your places yet. Unlock this \(PhoneDevice.name) and try again.")
        }
    }
    struct Place: Codable, Identifiable, Sendable, Equatable {
        var id = UUID().uuidString
        let name: String
        let latitude: Double
        let longitude: Double
        var enabled = false
        var inside: Bool?
        var pairing: String?
        var monitoredSince: Date?
        var observedAt: Date?
        var issue: String?

        mutating func reset(since: Date? = nil) {
            inside = nil
            monitoredSince = since
            observedAt = nil
            issue = nil
        }
    }
    private struct Pending: Codable, Sendable, Equatable {
        let event: PhonePlaceEvent
        let pairing: String
        var envelope: BridgeMessage?
        var laid: Date?
    }
    private struct State: Codable, Sendable, Equatable {
        var places: [Place] = []
        var pending: [Pending] = []
    }
    private(set) var places: [Place] = []
    var errorMessage: String?
    private(set) var locating = false
    private(set) var canMonitor = false
    private var state = State()
    private let storage = MobileLocalStorage()
    @ObservationIgnored private var mutationTask: Task<Void, Error>?
    private var available = false
    @ObservationIgnored private var restoring: Task<Void, Never>?
    private let file = URL.applicationSupportDirectory.appendingPathComponent("phone-places.json")
    private let location = CLLocationManager()
    @ObservationIgnored private var newName: String?
    @ObservationIgnored private var locationReply: CheckedContinuation<Place, any Error>?
    @ObservationIgnored private var locationRequest: UUID?
    @ObservationIgnored private var monitor: CLMonitor?
    @ObservationIgnored private var service: CLServiceSession?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var eventsGeneration = UUID()
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    @ObservationIgnored private var reconcileAgain = false
    @ObservationIgnored private var publishing = false

    var senseSetup: PhoneSenseEvent.Setup {
        let status = location.authorizationStatus
        let permission: String = switch status {
        case .authorizedAlways: "always"
        case .authorizedWhenInUse: "while-in-use"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "not determined"
        @unknown default: "unrecognized iOS status"
        }
        let precise = location.accuracyAuthorization == .fullAccuracy
        var missing: [String] = []
        if !available { missing.append("Places storage not ready; open NativeAgent and check Places") }
        else if state.places.isEmpty { missing.append("no place added yet") }
        else if !state.places.contains(where: \.enabled) { missing.append("enable a saved place in NativeAgent Settings → Places") }
        if status != .authorizedAlways { missing.append("choose Always location in \(PhoneDevice.name) Settings") }
        if !precise { missing.append("turn on Precise Location in \(PhoneDevice.name) Settings") }
        if !CLLocationManager.locationServicesEnabled() { missing.append("turn on Location Services in \(PhoneDevice.name) Settings → Privacy & Security") }
        return .init(enabled: available ? state.places.contains(where: \.enabled) : nil,
            required: "Location: Always and Precise Location", permission: "\(permission); precise \(precise ? "on" : "off")",
            missing: missing, detail: available ? "\(state.places.count) saved; \(state.places.filter(\.enabled).count) enabled"
                : "saved places not yet readable")
    }

    private override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyHundredMeters
        canMonitor = location.authorizationStatus == .authorizedAlways && location.accuracyAuthorization == .fullAccuracy
    }

    var restorationTask: Task<Void, Never>? {
        guard !available else { return nil }
        if let restoring { return restoring }
        let file = file
        let task = Task {
            defer { restoring = nil }
            do {
                let restored = try await Task.detached(priority: .utility) {
                    let data: Data
                    do { data = try Data(contentsOf: file) }
                    catch CocoaError.fileReadNoSuchFile { return State() }
                    return try JSONDecoder().decode(State.self, from: data)
                }.value
                state = restored
                places = restored.places
                available = true
                errorMessage = nil
                resume()
            } catch {
                errorMessage = "I couldn’t read your saved places. Unlock this \(PhoneDevice.name) and try again."
                PhoneSenses.shared.wake()
            }
        }
        restoring = task
        return task
    }

    private func save(_ change: @escaping (inout State) throws -> Void) async throws {
        await restorationTask?.value
        guard available else { throw DeviceSyncError.underlying(message: "Places storage is unavailable.") }
        let previous = mutationTask
        let task = Task {
            _ = await previous?.result
            var next = state
            try change(&next)
            guard next != state else { return }
            try await storage.checkpoint(next, to: file)
            state = next
            if places != next.places { places = next.places }
        }
        mutationTask = task
        try await task.value
    }

    func addHere(name: String, id: UUID) async throws -> Place {
        await restorationTask?.value
        do { try requireSettingsAvailable(); try Task.checkCancellation() }
        catch { throw Self.locationFailure(error) }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !locating, state.places.count < 20, !name.isEmpty, name.count <= 60,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw Self.locationFailure(PhoneLocalSetting.failure(
                "Choose a place name of 1–60 characters; at most 20 places can be saved, one at a time."))
        }
        return try await withTaskCancellationHandler {
            if Task.isCancelled { throw Self.locationFailure(CancellationError()) }
            return try await withCheckedThrowingContinuation { reply in
                locationReply = reply; locationRequest = id
                newName = name; locating = true
                if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
                else { requestFix() }
            }
        } onCancel: {
            Task { @MainActor in
                guard self.locationRequest == id, self.newName != nil else { return }
                self.location.stopUpdatingLocation()
                self.finishLocation(.failure(Self.locationFailure(CancellationError())))
            }
        }
    }

    func readPlace(id: String) async throws -> Place? {
        await restorationTask?.value
        _ = await mutationTask?.result
        let file = file
        return try await Task.detached(priority: .utility) { () throws -> Place? in
            let data: Data
            do { data = try Data(contentsOf: file) }
            catch CocoaError.fileReadNoSuchFile { return nil }
            return try JSONDecoder().decode(State.self, from: data).places.first { $0.id == id }
        }.value
    }

    private static func locationFailure(_ error: any Error) -> WireFailure {
        WireFailure(code: "place_not_saved", message: "The place was not saved.", cause: error.localizedDescription, effects: .none)
    }

    private func finishLocation(_ result: Result<Place, any Error>) {
        let reply = locationReply
        locationReply = nil; locationRequest = nil; locating = false; newName = nil
        reply?.resume(with: result)
    }

    private func requestFix() {
        guard newName != nil else { return }
        switch location.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: location.requestLocation()
        case .denied, .restricted:
            errorMessage = "Allow location in \(PhoneDevice.name) Settings to save this place."
            finishLocation(.failure(Self.locationFailure(PhoneLocalSetting.failure(
                "Allow location in \(PhoneDevice.name) Settings to save this place."))))
        default: break
        }
    }

    func setEnabled(_ id: String, _ enabled: Bool, authority: PhoneSettingWrite) async {
        let pairing = AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests)
        guard !enabled || pairing != nil else {
            errorMessage = "Pair this \(PhoneDevice.name) with your Mac before enabling a place."; return
        }
        guard !enabled || iCloudBridge.shared.usesCloudKitDeviceTransport else {
            errorMessage = "Places need the paired CloudKit connection to your Mac."; return
        }
        do {
            try await save { state in
                guard let index = state.places.firstIndex(where: { $0.id == id }) else { throw PhoneLocalSetting.failure("This place is no longer saved.") }
                try authority.checkMutation(String(state.places[index].enabled), raising: enabled && !state.places[index].enabled)
                state.places[index].enabled = enabled
                state.places[index].reset()
                state.places[index].pairing = enabled ? pairing : nil
                if !enabled { state.pending.removeAll { $0.event.placeID == id } }
            }
            try authority.check(raising: enabled)
            if enabled { location.requestAlwaysAuthorization() }
            resume()
        } catch { errorMessage = error.localizedDescription }
    }

    func remove(_ id: String) async {
        do {
            try await save { state in
                state.places.removeAll { $0.id == id }
                state.pending.removeAll { $0.event.placeID == id }
            }
            resume()
        } catch { errorMessage = error.localizedDescription }
    }

    func resume() {
        if !available { _ = restorationTask; return }
        reconcileAgain = true
        guard reconcileTask == nil else { return }
        reconcileTask = Task {
            while reconcileAgain {
                reconcileAgain = false
                await reconcile()
            }
            reconcileTask = nil
            PhoneSenses.shared.wake()
            await publish()
        }
    }

    private func reconcile() async {
        do {
            guard let store = iCloudBridge.shared.pairingStore else { throw DeviceSyncError.notConfigured }
            let pairing = try store.sensePairingIdentity()
            try await save { state in
                for index in state.places.indices where state.places[index].enabled && state.places[index].pairing != pairing {
                    state.places[index].enabled = false
                    state.places[index].reset()
                }
                state.pending.removeAll { $0.pairing != pairing }
            }
        } catch { errorMessage = error.localizedDescription; return }
        canMonitor = location.authorizationStatus == .authorizedAlways && location.accuracyAuthorization == .fullAccuracy
        if monitor == nil { monitor = await CLMonitor("NativeAgentPlaces") }
        guard let monitor else { return }
        let identifiers = await monitor.identifiers
        guard !reconcileAgain else { return }
        let since = Date()
        do {
            try await save { state in
                for index in state.places.indices {
                    let place = state.places[index]
                    if !self.canMonitor || !place.enabled { state.places[index].reset() }
                    else if !identifiers.contains(place.id) || place.monitoredSince == nil {
                        state.places[index].reset(since: since)
                    }
                }
            }
        } catch { errorMessage = error.localizedDescription; return }
        let enabled = state.places.filter { $0.enabled && canMonitor && $0.monitoredSince != nil }
        if enabled.isEmpty { service?.invalidate(); service = nil }
        else if service == nil { service = CLServiceSession(authorization: .always) }
        for id in identifiers where !enabled.contains(where: { $0.id == id && $0.monitoredSince != since }) {
            await monitor.remove(id)
        }
        for place in enabled where place.monitoredSince == since {
            await monitor.add(CLMonitor.CircularGeographicCondition(
                center: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude), radius: 200),
                identifier: place.id)
        }
        for place in enabled {
            guard let last = await monitor.record(for: place.id)?.lastEvent else { continue }
            do { try await observed(last) }
            catch { errorMessage = error.localizedDescription }
        }
        guard !enabled.isEmpty else {
            eventsGeneration = UUID()
            eventsTask?.cancel(); eventsTask = nil
            return
        }
        guard eventsTask == nil else { return }
        let generation = UUID()
        eventsGeneration = generation
        eventsTask = Task {
            defer { if eventsGeneration == generation { eventsTask = nil } }
            do {
                for try await event in await monitor.events {
                    guard !Task.isCancelled, eventsGeneration == generation else { return }
                    do { try await observed(event) }
                    catch { errorMessage = error.localizedDescription }
                    PhoneSenses.shared.wake()
                    await publish()
                }
            } catch {
                guard !Task.isCancelled, eventsGeneration == generation else { return }
                errorMessage = "Place monitoring stopped: \(error.localizedDescription)"
            }
            guard !Task.isCancelled, eventsGeneration == generation else { return }
            do {
                try await save { state in
                    for index in state.places.indices { state.places[index].reset() }
                }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private static func issue(_ event: CLMonitor.Event) -> String? {
        if event.authorizationDeniedGlobally { return "Location Services are off." }
        if event.authorizationDenied || event.authorizationRestricted { return "Location access is off." }
        if event.accuracyLimited { return "I need Precise Location here." }
        if event.conditionLimitExceeded { return "This \(PhoneDevice.name) has reached its place limit." }
        if event.conditionUnsupported { return "This \(PhoneDevice.name) can’t monitor this place." }
        if event.persistenceUnavailable { return "This \(PhoneDevice.name) can’t save this monitor." }
        if event.serviceSessionRequired || event.insufficientlyInUse { return "Open the app to resume monitoring." }
        if event.authorizationRequestInProgress { return "Waiting for location access." }
        return event.state == .satisfied || event.state == .unsatisfied ? nil : "I can’t tell if you’re here yet."
    }

    private func observed(_ event: CLMonitor.Event) async throws {
        try await save { state in
            guard self.canMonitor,
                  let index = state.places.firstIndex(where: { $0.id == event.identifier && $0.enabled }),
                  let pairing = state.places[index].pairing,
                  pairing == AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests),
                  let since = state.places[index].monitoredSince, event.date >= since,
                  event.date > (state.places[index].observedAt ?? .distantPast), event.date <= Date() else { return }
            let place = state.places[index]
            state.places[index].observedAt = event.date
            state.places[index].issue = Self.issue(event)
            guard state.places[index].issue == nil else {
                state.places[index].inside = nil
                return
            }
            let inside = event.state == .satisfied
            state.places[index].inside = inside
            guard place.inside != inside, place.inside != nil || inside else { return }
            guard state.pending.count < 128 else {
                state.places[index].inside = nil
                state.places[index].observedAt = place.observedAt
                state.places[index].issue = "I’m waiting to sync earlier visits."
                return
            }
            let reading = PhonePlaceEvent(id: "place-\(place.id)-\(event.date.timeIntervalSince1970)-\(inside)",
                placeID: place.id, name: place.name,
                transition: place.inside == nil ? .at : inside ? .arrived : .left, timestamp: event.date)
            state.pending.append(Pending(event: reading, pairing: pairing))
        }
    }

    func publish() async {
        if !available { _ = restorationTask; return }
        guard reconcileTask == nil, !publishing else { return }
        guard iCloudBridge.shared.usesCloudKitDeviceTransport else {
            if !state.pending.isEmpty { errorMessage = "Place events are waiting for the paired CloudKit connection." }
            return
        }
        publishing = true
        defer { publishing = false }
        var blocked: Set<String> = []
        while let pending = state.pending.first(where: { $0.laid == nil && !blocked.contains($0.event.placeID) }) {
            guard pending.pairing == AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) else { return }
            guard state.places.contains(where: { $0.id == pending.event.placeID && $0.enabled }) else {
                blocked.insert(pending.event.placeID)
                continue
            }
            do {
                let key = try await PhoneSigningIdentity.shared.key()
                let device = DeviceApprovalSignature.deviceID(publicKey: key.publicKey.rawRepresentation)
                _ = try await iCloudBridge.shared.sendChatMessage(id: pending.event.id,
                    text: String(decoding: try JSONEncoder().encode(pending.event), as: UTF8.self),
                    metadata: ["kind": PhonePlaceEvent.messageKind, "device": device], preparedMessage: pending.envelope,
                    expectedPairing: pending.pairing,
                    onPrepared: { message in
                        guard self.state.pending.contains(where: { $0.event.id == pending.event.id }),
                              pending.pairing == AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) else {
                            throw CancellationError()
                        }
                        try await self.save { state in
                            if let index = state.pending.firstIndex(where: { $0.event.id == pending.event.id }) {
                                state.pending[index].envelope = message
                            }
                        }
                    })
                let laid = Date()
                try await save { state in
                    if let index = state.pending.firstIndex(where: { $0.event.id == pending.event.id }) { state.pending[index].laid = laid }
                }
            } catch {
                blocked.insert(pending.event.placeID)
                errorMessage = "Place events are waiting to sync: \(error.localizedDescription)"
            }
        }
    }

    func settle(_ held: PhoneHand.Hold, readFrom began: Date) async {
        let pairing = AgentNameCache.fingerprint(held.secret)
        do {
            let taken = Set(try state.pending.filter { pending in
                guard pending.pairing == pairing, let laid = pending.laid, laid < began else { return false }
                return try held.store.thing(ZoneName.letter(pending.event.id)) == nil
            }.map(\.event.id))
            guard !taken.isEmpty else { return }
            let wasFull = state.pending.count >= 128
            try await save { $0.pending.removeAll { taken.contains($0.event.id) } }
            if wasFull { resume() }
        } catch { errorMessage = "What the Mac took could not be saved: \(error.localizedDescription)" }
    }

    func lettersAreGone() async {
        guard state.pending.contains(where: { $0.laid != nil }) else { return }
        do { try await save { state in for index in state.pending.indices { state.pending[index].laid = nil } } }
        catch { errorMessage = "Place events are waiting to sync: \(error.localizedDescription)" }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        canMonitor = manager.authorizationStatus == .authorizedAlways && manager.accuracyAuthorization == .fullAccuracy
        if locating { requestFix() }
        if monitor != nil { resume() }
        else if available { PhoneSenses.shared.wake() }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let name = newName else { return }
        let request = locationRequest
        guard let fix = locations.last, (0...200).contains(fix.horizontalAccuracy),
              abs(fix.timestamp.timeIntervalSinceNow) < 60 else {
            errorMessage = "A precise current location was unavailable. Try saving this place again with Precise Location enabled."
            finishLocation(.failure(Self.locationFailure(PhoneLocalSetting.failure(
                "A precise current location was unavailable. Enable Precise Location and save again."))))
            return
        }
        let latitude = fix.coordinate.latitude, longitude = fix.coordinate.longitude
        guard let request else { return }
        let place = Place(id: request.uuidString, name: name, latitude: latitude, longitude: longitude)
        newName = nil
        Task {
            do {
                try await save { $0.places.append(place) }
                if locationRequest == request { finishLocation(.success(place)) }
                resume()
            }
            catch {
                errorMessage = error.localizedDescription
                if locationRequest == request { finishLocation(.failure(error)) }
            }
        }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard newName != nil else { return }
        errorMessage = error.localizedDescription
        finishLocation(.failure(Self.locationFailure(error)))
    }
}

struct PhonePlacesSettings: View {
    private let places = PhonePlaces.shared
    private var session: FacePageSession { iCloudSyncEngine.shared.pageSessions.page("phone-places") }
    var body: some View {
        FaceView(face: face, door: door, session: session).task { places.resume() }
    }

    private var face: PartFace {
        var sections: [PartFace.Section] = [.init(id: "places", title: "Places", footer: """
            Enabled place names and arrival/departure times travel through your paired iCloud connection to the Mac and its selected AI provider. \
            Saved names and switches are shared when requested, including disabled places; coordinates stay on this \(PhoneDevice.name). Places cover about 200 metres. \
            iOS may delay updates. Save a location, then enable its place.
            """, rows: places.places.map { place in
                .init(id: place.id, title: place.name, detail: place.issue, actions: [.init(id: "delete", label: "Delete", role: .destructive,
                    call: .init("phone.place.remove", ["id": .string(place.id)]))],
                    control: .init(on: place.enabled, call: .init("phone.place.enable", ["id": .string(place.id)])))
            })]
        if places.places.contains(where: \.enabled), !places.canMonitor {
            sections.append(.init(id: "permission", rows: [.init(id: "settings", title: "Enabled places need Always and Precise Location.",
                actions: [.init(id: "open", label: "Open \(PhoneDevice.name) Settings", call: .init("phone.settings.open"))])]))
        }
        sections.append(.init(id: "new-place", title: "Save this location", rows: [], block: .init(kind: "form", key: "new-place",
            fields: [.init(id: "name", label: "Place name", value: .string("Home"), placeholder: "Home, Work, or another name", required: true)],
            submit: [.init(id: "save", label: "Save this location", call: .init("phone.place.add"),
                           unavailable: places.places.count >= 20 ? "At most 20 places can be saved." : nil)])))
        if let error = places.errorMessage { sections.append(.init(id: "issue", rows: [.init(id: "cause", title: error, tone: .failed)])) }
        return PartFace(sections: sections)
    }

    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: { _ in }, waitingOn: "this \(PhoneDevice.name)'s location and saved places") { submission in
            if submission.checking {
                do {
                    if submission.expectedCall.action == "phone.place.add" {
                        if let place = try await places.readPlace(id: submission.id.uuidString) {
                            return .init(words: "Saved " + place.name + ".", effects: .known, accepted: true,
                                committed: [.init(id: "name", value: .string("Home"))])
                        }
                        return .init(words: "The completed save left no place with this request's identity. You can try again.",
                            effects: .none, accepted: true)
                    }
                    if let id = submission.expectedCall.args["id"]?.stringValue {
                        let saved = try await places.readPlace(id: id)
                        if submission.expectedCall.action == "phone.place.remove", saved == nil {
                            return .init(words: "The place is no longer saved.", effects: .known, accepted: true)
                        }
                        if submission.expectedCall.action == "phone.place.enable", let saved {
                            let value = saved.enabled ? "on" : "off"
                            if value == submission.value {
                                return .init(effects: .known, accepted: true, committed: [.init(id: "value", value: .string(value))])
                            }
                        }
                    }
                    return .init(words: "The saved places do not confirm this change.", effects: .unknown)
                } catch { return .interrupted(error) }
            }
            do {
                switch submission.expectedCall.action {
                case "phone.place.add":
                    guard let name = submission.values?["name"]?.stringValue else {
                        throw WireFailure(code: "place_name_required", message: "Enter a place name.", cause: nil, effects: .none)
                    }
                    let place = try await places.addHere(name: name, id: submission.id)
                    return .init(words: "Saved \(place.name). Enable its switch to share arrivals and departures.", effects: .known, accepted: true,
                        committed: [.init(id: "name", value: .string("Home"))])
                case "phone.place.enable":
                    guard let id = submission.expectedCall.args["id"]?.stringValue, let value = submission.value,
                          ["on", "off"].contains(value),
                          let control = places.settingControls.first(where: { $0.id == "phone.places.\(id.lowercased()).enabled" }),
                          let write = control.write else { throw PhoneLocalSetting.refusal("Read the saved place again before changing its switch.") }
                    try await write(value == "on" ? "true" : "false", .person)
                    let saved = try control.read()
                    return .init(effects: .known, accepted: true, committed: [.init(id: "value", value: .string(saved == "true" ? "on" : "off"))])
                case "phone.place.remove":
                    guard let id = submission.expectedCall.args["id"]?.stringValue,
                          places.places.contains(where: { $0.id == id }) else { throw PhoneLocalSetting.refusal("Read the saved place before deleting it.") }
                    places.errorMessage = nil
                    await places.remove(id)
                    if let error = places.errorMessage { throw PhoneLocalSetting.failure(error) }
                    return .init(words: "Place deleted.", effects: .known, accepted: true)
                case "phone.settings.open":
                    try await PhoneLocalSetting.openSettings()
                    return .init(effects: .none, accepted: true)
                default: throw PhoneLocalSetting.refusal("This Places action is unavailable.")
                }
            } catch { return .interrupted(error) }
        }
    }
}
