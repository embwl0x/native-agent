import PersistenceCore
// Blueprint: | `ActivityAnswer.swift` | `ActivityAnswer`: which apps were in front and for how long, the kept rows and what recording leaves out |

package struct ActivityAnswer: DoorAnswer {
    package struct AppTime: Codable, Sendable {
        let appName: String
        let seconds: Double
        let bundleId: String
        let spanCount: Int
        let eventCount: Int
    }

    package struct Bucket: Codable, Sendable {
        let start: Double
        let end: Double
        let appName: String
        let seconds: Double
        let bundleId: String
        let spanCount: Int
        let eventCount: Double
    }

    package struct Span: Codable, Sendable {
        let appName: String
        let titleRedacted: String?
        let seconds: Double
        let startedAt: Double
        let endedAt: Double?
        let bundleId: String
        let eventCount: Int
        let closeReason: String?
    }

    package struct Limits: Codable, Sendable {
        let titlesRecorded: Bool
        let browserTitlesRecorded: Bool
        let appNameOnlyMode: Bool
        let excludedAppCount: Int
        let retentionDays: Int
        let note: String
    }

    let totalSeconds: Double
    let topApps: [AppTime]
    let buckets: [Bucket]
    let exemplars: [Span]
    let truncated: [String]
    let from: Double
    let to: Double
    let timezone: String
    let rowCap: Int
    let recordingLimits: Limits
}
