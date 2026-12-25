import Foundation
import NativeAgentCore
import NativeAgentShared
import CoreLocation
import PersistenceCore
// Blueprint: | `MacLocationReader.swift` | Held fixes, bounded waits for CoreLocation replies, and the ask that waits for its answer |

@MainActor
public final class MacLocationReader: NSObject, @preconcurrency CLLocationManagerDelegate {
    private static let shared = MacLocationReader()
    private let manager = CLLocationManager()
    private var waiters: [UUID: ScopedWaiter] = [:]
    private var results: [UUID: JSONValue] = [:]
    private var asking: [UUID: ScopedWaiter] = [:]
    private var requesting = false
    private var heard: CLAuthorizationStatus?
    private var awaitingAuthorization = false
    public nonisolated static var authorizationStatus: CLAuthorizationStatus {
        return CLLocationManager().authorizationStatus
    }

    override private init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    public static func requestAuthorization() async {
        guard shared.manager.authorizationStatus == .notDetermined else { return }
        let id = UUID(), answered = ScopedWaiter()
        shared.asking[id] = answered
        shared.manager.requestWhenInUseAuthorization()
        await answered.park()
        shared.asking[id] = nil
    }

    public static func read(context: MacOperationContext) async throws -> JSONValue { try await shared.read(context: context) }

    private var held: CLLocation? {
        guard let fix = manager.location, fix.horizontalAccuracy >= 0 else { return nil }
        return fix
    }

    private func read(context: MacOperationContext) async throws -> JSONValue {
        guard !Task.isCancelled, !context.expired else { throw context.cancellationError }
        if let held {
            if !requesting { request() }
            return try Self.fix(held)
        }
        let id = UUID(), done = ScopedWaiter()
        waiters[id] = done
        defer {
            waiters.removeValue(forKey: id)
            results.removeValue(forKey: id)
        }
        if !requesting { request() }
        let watched = context.life.map { ($0, $0.attach(Self.life)) }
        defer { if case let (watch, id)? = watched { watch.detach(id) } }
        await done.park(budget: context.waitBudget.capped(seconds: 30))
        try Task.checkCancellation()
        guard let result = results[id] else {
            if waiters.count == 1 { requesting = false; awaitingAuthorization = false }
            return Self.noFix("Location Services did not return a fix before the deadline.")
        }
        return result
    }

    private static let life = CallLife(what: "Location Services") {
        guard CLLocationManager.locationServicesEnabled() else { return .dead("Location Services are switched off on this Mac") }
        switch await MainActor.run(body: { shared.heard }) {
        case .authorizedAlways?, .authorizedWhenInUse?: return .alive
        case .denied?, .restricted?: return .dead("macOS refused Location Services access")
        default: return .unknown
        }
    }

    private func request() {
        guard let heard else {
            requesting = true
            awaitingAuthorization = true
            return
        }
        switch heard {
        case .authorizedAlways, .authorizedWhenInUse:
            requesting = true
            manager.requestLocation()
        default: finish(Self.failure("location_not_allowed", "NativeAgent needs Location Services. Allow it on the permission card."))
        }
    }

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        heard = manager.authorizationStatus
        if manager.authorizationStatus != .notDetermined { for answered in asking.values { answered.resume() } }
        NotificationCenter.default.post(MacIntegrationPermissionStore.DidChange.permissionsChanged(root: nil))
        switch manager.authorizationStatus {
        case .denied, .restricted:
            finish(Self.failure("location_not_allowed", "Location Services access was refused by macOS. Allow it on the permission card."))
        default:
            guard awaitingAuthorization else { break }
            awaitingAuthorization = false
            request()
        }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.filter({ $0.horizontalAccuracy >= 0 }).max(by: { $0.timestamp < $1.timestamp }) else {
            finish(.object(["status": .string("unknown"), "reason": .string("location_unconfirmed"), "effects": .string("none"),
                "detail": .string("CoreLocation answered without a valid location fix.")]))
            return
        }
        do { finish(try Self.fix(fix)) }
        catch { finish(Self.noFix(error.localizedDescription)) }
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(Self.noFix(error.localizedDescription))
    }

    private static func fix(_ location: CLLocation) throws -> JSONValue {
        NotificationCenter.default.post(MacIntegrationPermissionStore.DidChange.permissionsChanged(root: nil))
        return try PlaceFix(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, accuracyM: location.horizontalAccuracy,
            source: "this Mac", at: NativeTimestampFormat.plainZulu(location.timestamp),
            ageSeconds: Int64(max(0, -location.timestamp.timeIntervalSinceNow))).read()
    }

    private static func noFix(_ why: String) -> JSONValue {
        failure("location_unavailable", "This Mac has no location fix: \(why) Try phone.location or give a place.")
    }

    private static let savedCity = """
         For a nearby place or the weather, read the user's saved home city with memory.recall first; if there is none, ask once and save the \
        answer with memory.commit (provenance:told, provenance_by naming the user). Say it is the saved home city, never a current fix, and never \
        infer a city from the timezone or save another agent's suggestion.
        """

    private static func failure(_ reason: String, _ detail: String) -> JSONValue {
        .object(["status": .string("failed"), "reason": .string(reason), "detail": .string(detail + savedCity), "effects": .string("none"),
                 "remedy": reason == "location_not_allowed" ? SystemPermissionPreflight.remedy("location") ?? .null : .null])
    }

    private func finish(_ result: JSONValue) {
        requesting = false
        awaitingAuthorization = false
        let waiting = waiters
        waiters = [:]
        for (id, done) in waiting {
            results[id] = result
            done.resume()
        }
    }
}
