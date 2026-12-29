import Foundation

// Blueprint: | `PhoneSenseEvent.swift` | Authenticated phone observations and setup evidence; confidence never proves absence |
public struct PhoneSenseEvent: Codable, Sendable, Equatable, Identifiable {
    public enum Source: String, Codable, Sendable, Hashable, CaseIterable {
        case places, location, motion, focus, charging, battery, headphones, network, music, photos
        public var title: String {
            switch self {
            case .places: "Places"
            case .location: "Location"
            case .motion: "Motion"
            case .focus: "Focus"
            case .charging: "Sleep clues"
            case .battery: "Battery"
            case .headphones: "Headphones"
            case .network: "Connection"
            case .music: "Apple Music"
            case .photos: "Photos today"
            }
        }
    }
    public enum LocationAuthorization: String, Codable, CaseIterable, Sendable {
        case always, whileInUse, denied, restricted, notDetermined, unrecognized

        public var permitsFix: Bool { self == .always || self == .whileInUse }

        fileprivate var legacyPermission: String {
            switch self {
            case .always: "always"
            case .whileInUse: "while using the app"
            case .denied: "denied"
            case .restricted: "restricted"
            case .notDetermined: "not determined"
            case .unrecognized: "unrecognized iOS status"
            }
        }
    }

    public struct LocationFix: Codable, Sendable, Equatable {
        public let latitude: Double
        public let longitude: Double
        public let accuracy: Double

        public init(latitude: Double, longitude: Double, accuracy: Double) {
            self.latitude = latitude
            self.longitude = longitude
            self.accuracy = accuracy
        }

        var isValid: Bool { (-90...90).contains(latitude) && (-180...180).contains(longitude) && accuracy.isFinite && accuracy >= 0 }

        var summary: String {
            "latitude \(latitude), longitude \(longitude), within \(accuracy) m"
        }

        fileprivate init?(legacySummary: String?) {
            guard let words = legacySummary?.split(separator: " "), words.count == 7,
                  words[0] == "latitude", words[1].hasSuffix(","), words[2] == "longitude", words[3].hasSuffix(","),
                  words[4] == "within", words[6] == "m",
                  let latitude = Double(words[1].dropLast()), let longitude = Double(words[3].dropLast()),
                  let accuracy = Double(words[5]) else { return nil }
            self.latitude = latitude; self.longitude = longitude; self.accuracy = accuracy
            guard isValid else { return nil }
        }
    }

    public struct Setup: Codable, Sendable, Equatable {
        public let enabled: Bool?
        public let required: String
        public let permission: String
        public let missing: [String]
        public let detail: String
        public let locationAuthorization: LocationAuthorization?

        fileprivate enum CodingKeys: String, CodingKey {
            case enabled, required, permission, missing, detail, locationAuthorization
        }

        public init(enabled: Bool?, required: String, permission: String, missing: [String], detail: String = "") {
            self.enabled = enabled; self.required = required; self.permission = permission
            self.missing = missing; self.detail = detail
            locationAuthorization = nil
        }
        public init(enabled: Bool?, locationAuthorization: LocationAuthorization, missing: [String], detail: String) {
            self.enabled = enabled; self.locationAuthorization = locationAuthorization
            required = "Location Always"; permission = locationAuthorization.legacyPermission
            self.missing = missing; self.detail = detail
        }
        var isValid: Bool {
            required.count <= 160 && permission.count <= 160 && detail.count <= 240
                && missing.count <= 8 && missing.allSatisfy { $0.count <= 240 }
        }
        public var line: String {
            "app \(enabled.map { $0 ? "on" : "off" } ?? "unreadable"); \(required): \(permission)"
                + (detail.isEmpty ? "" : "; \(detail)")
                + (missing.isEmpty ? "; setup complete at this observation" : "; missing: " + missing.joined(separator: ", "))
        }
    }
    public let id: String
    public var device: String?
    public let source: Source
    public let value: String
    public let timestamp: Date
    public let localNight: Bool?
    public let setup: Setup?
    public let confidence: String?
    public let activityStartedAt: Date?
    private let storedUnderwayAt: Date?
    public let locationFix: LocationFix?
    private let storedSummary: String?
    private let locationFormat: LocationFormat?

    private enum LocationFormat: String, Codable, Sendable { case typed }
    private enum CodingKeys: String, CodingKey {
        case id, device, source, value, timestamp, localNight, setup, confidence, activityStartedAt, locationFix, locationFormat
        case storedUnderwayAt = "activityUnderwayAt"
        case storedSummary = "summary"
    }

    public static let motionWindow: TimeInterval = 15 * 60

    public var activityUnderwayAt: Date? {
        storedUnderwayAt ?? activityStartedAt.flatMap { abs(timestamp.timeIntervalSince($0) - Self.motionWindow) < 1 ? $0 : nil }
    }
    public var activityBeganAt: Date? { activityUnderwayAt == nil ? activityStartedAt : nil }

    public var movementBeganAt: Date? {
        guard isMovement, let began = activityBeganAt, began <= timestamp, timestamp.timeIntervalSince(began) < Self.motionWindow else { return nil }
        return began
    }

    public var reportedValue: String {
        source == .motion ? value.replacingOccurrences(of: "driving", with: "in a vehicle") : value
    }

    public var summary: String? { locationFix?.summary ?? storedSummary }
    public var permitsLocationFix: Bool {
        guard source == .location, isSetup, let setup, setup.enabled == true else { return false }
        if locationFormat == .typed { return setup.locationAuthorization?.permitsFix == true }
        return LocationAuthorization.allCases.contains { $0.permitsFix && $0.legacyPermission == setup.permission }
    }
    public var observedLocation: LocationFix? {
        guard source == .location, value == "known" else { return nil }
        if locationFormat == .typed { return locationFix }
        return LocationFix(legacySummary: storedSummary)
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        device = try fields.decodeIfPresent(String.self, forKey: .device)
        source = try fields.decode(Source.self, forKey: .source)
        value = try fields.decode(String.self, forKey: .value)
        timestamp = try fields.decode(Date.self, forKey: .timestamp)
        localNight = try fields.decodeIfPresent(Bool.self, forKey: .localNight)
        setup = try fields.decodeIfPresent(Setup.self, forKey: .setup)
        confidence = try fields.decodeIfPresent(String.self, forKey: .confidence)
        activityStartedAt = try fields.decodeIfPresent(Date.self, forKey: .activityStartedAt)
        storedUnderwayAt = try fields.decodeIfPresent(Date.self, forKey: .storedUnderwayAt)
        storedSummary = try fields.decodeIfPresent(String.self, forKey: .storedSummary)
        locationFormat = fields.contains(.locationFormat) ? try fields.decode(LocationFormat.self, forKey: .locationFormat) : nil
        locationFix = fields.contains(.locationFix) ? try fields.decode(LocationFix.self, forKey: .locationFix) : nil
        if let setup, try fields.nestedContainer(keyedBy: Setup.CodingKeys.self, forKey: .setup).contains(.locationAuthorization),
           setup.locationAuthorization?.legacyPermission != setup.permission {
            throw DecodingError.dataCorruptedError(forKey: .setup, in: fields, debugDescription: "Invalid typed Location authorization.")
        }
        guard hasValidLocationEvidence else {
            throw DecodingError.dataCorruptedError(forKey: .locationFormat, in: fields, debugDescription: "Invalid phone Location evidence.")
        }
    }

    public init(id: String = UUID().uuidString, source: Source, value: String, timestamp: Date = Date(), localNight: Bool? = nil,
                setup: Setup? = nil, confidence: String? = nil, activityStartedAt: Date? = nil, activityUnderwayAt: Date? = nil,
                summary: String? = nil, locationFix: LocationFix? = nil) {
        self.id = id; self.source = source; self.value = value
        self.timestamp = timestamp; self.localNight = localNight
        self.setup = setup; self.confidence = confidence; self.activityStartedAt = activityStartedAt
        storedUnderwayAt = activityUnderwayAt
        self.locationFix = locationFix; storedSummary = locationFix?.summary ?? summary
        locationFormat = source == .location ? .typed : nil
    }
    public var isSetup: Bool { value == "setup" }

    private var hasValidLocationEvidence: Bool {
        guard locationFormat == .typed else { return locationFix == nil && setup?.locationAuthorization == nil }
        guard source == .location else { return false }
        if isSetup { return setup?.locationAuthorization != nil && locationFix == nil }
        if value == "known" { return setup == nil && locationFix?.isValid == true }
        return setup == nil && locationFix == nil
    }
    public var supportsPresenceInference: Bool {
        (confidence == nil && activityStartedAt == nil && storedUnderwayAt == nil) || confidence == "medium" || confidence == "high"
    }
    public var isMovement: Bool {
        guard source == .motion, !isSetup, supportsPresenceInference else { return false }
        let flags = value.split(separator: "+")
        return !flags.contains("unknown") && flags.contains { ["walking", "running", "cycling", "driving"].contains(String($0)) }
    }

    private static let batteryValues = Set((0...100).map(String.init) + ["unknown", "disabled"])

    public var isValid: Bool {
        let values: Set<String> = switch source {
        case .places: []
        case .location: ["known", "unknown", "disabled"]
        case .motion: ["stationary", "walking", "running", "cycling", "driving", "unknown", "disabled"]
        case .focus: ["on", "off", "unknown", "disabled"]
        case .charging: ["charging", "unplugged", "unknown", "disabled"]
        case .battery: Self.batteryValues
        case .headphones: ["headphones_route", "bluetooth_route", "other_route", "unknown", "disabled"]
        case .network: ["wifi", "cellular", "wired", "other", "unavailable", "unknown", "disabled"]
        case .music: ["playing", "paused", "stopped", "interrupted", "seeking", "unknown", "disabled"]
        case .photos: []
        }
        let flags = source == .motion ? value.split(separator: "+").map(String.init) : []
        let validValue = isSetup ? setup?.isValid == true
            : source == .motion ? !flags.isEmpty && flags.count <= 6 && Set(flags).count == flags.count && flags.allSatisfy(values.contains)
                && (flags.count == 1 || !flags.contains("disabled"))
            : source == .photos ? ["unknown", "disabled"].contains(value) || (Int(value).map { $0 >= 0 && String($0) == value } ?? false)
            : values.contains(value)
        return UUID(uuidString: id) != nil && validValue && value.count <= 100
            && timestamp.timeIntervalSince1970.isFinite && timestamp.timeIntervalSinceNow <= 60
            && (source == .charging || localNight == nil)
            && (isSetup || setup == nil) && (storedSummary?.count ?? 0) <= 300
            && hasValidLocationEvidence
            && (confidence == nil || (source == .motion && ["low", "medium", "high"].contains(confidence!)))
            && [activityStartedAt, storedUnderwayAt].allSatisfy {
                $0.map { source == .motion && $0.timeIntervalSince1970.isFinite && $0 <= timestamp } ?? true
            }
    }
}
