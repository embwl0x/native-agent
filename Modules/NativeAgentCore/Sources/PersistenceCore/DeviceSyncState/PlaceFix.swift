import Foundation
// Blueprint: | `PlaceFix.swift` | `PlaceFix`: where the Mac, the phone or the saved home is, as every location read answers it |

public struct PlaceFix: DoorAnswer {
    public let latitude: Double?
    public let longitude: Double?
    public let accuracyM: Double?
    public let home: String?
    public let source: String
    public let at: String?
    public let ageSeconds: Int64?

    public init(latitude: Double, longitude: Double, accuracyM: Double, source: String, at: String, ageSeconds: Int64) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyM = accuracyM
        home = nil
        self.source = source
        self.at = at
        self.ageSeconds = ageSeconds
    }

    public init(home: String, source: String) {
        latitude = nil
        longitude = nil
        accuracyM = nil
        self.home = home
        self.source = source
        at = nil
        ageSeconds = nil
    }

    public func read() throws -> JSONValue { try answer(status: "ok", ["effects": .string("none")]) }
}
