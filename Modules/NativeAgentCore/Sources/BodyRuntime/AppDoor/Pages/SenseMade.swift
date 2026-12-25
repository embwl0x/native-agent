import PersistenceCore
// Blueprint: | `SenseMade.swift` | `SenseMade`: a sense tried or kept, or the material one would read; `SenseActed`: the page an installed sense gave back after its act |

struct SenseMade: DoorAnswer {
    struct NextWake: Codable, Sendable {
        let wake: String
        let at: String
    }

    var place: String
    var page: String?
    var senseId: String?
    var version: Int?
    var trialId: String?
    var digest: String?
    var trialRetention: String?
    var nextCall: DoorCall?
    var material: JSONValue?
    var kit: String?
    var detail: String?
    var nextWakes: [NextWake]?
    var nextWakesError: String?
    var notOnClock: [String]?
    var timing: [String: Double]?

    mutating func scheduled(_ told: [String: JSONValue]) {
        detail = told["detail"]?.stringValue
        nextWakesError = told["next_wakes_error"]?.stringValue
        notOnClock = told["not_on_clock"]?.arrayValue?.compactMap(\.stringValue)
        nextWakes = told["next_wakes"]?.arrayValue?.compactMap { row in
            guard let wake = row.objectValue?["wake"]?.stringValue, let at = row.objectValue?["at"]?.stringValue else { return nil }
            return NextWake(wake: wake, at: at)
        }
    }
}

struct SenseActed: DoorAnswer {
    let page: String?
    let provenance: String?
}
