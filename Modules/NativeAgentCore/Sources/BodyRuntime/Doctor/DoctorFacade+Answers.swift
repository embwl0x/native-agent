import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DoctorFacade+Answers.swift` | `DoctorCheckEntry`: one check as Doctor answers and takes it; what `doctor.run` and `doctor.repair` answer |

struct DoctorCheckEntry: DoorThing {
    static let kind = "check"

    let id: String
    let title: String
    let status: String
    let detail: String
    var harm: String?
    var repairAvailable: Bool?
    var humanAction: String?
    var owner: String?
    var remedy: JSONValue?
    var receipt: String?

    init(_ check: CheckResult, detail: String) {
        id = check.id
        title = check.title
        status = check.status
        self.detail = detail
    }
}

struct DoctorAnswer: DoorAnswer {
    let checks: [DoctorCheckEntry]
    let faults: [FaultEntry]
    let faultsUnread: [String: String]?
    let reportStatus: String
    let reportAvailability: String
    let reportIssue: String?
    let reportCompletedAt: String?
    let runInProgress: String?
    let repaired: Bool
    let activePathStatus: String
    let activePathCheckIds: [String]
    let activeProviderID: String?
    let activeProviderStatus: String
    let currentRouteIssue: String?
    let backupNow: BackupReading
    let statusScopeNote: String
    let next: String?
}

struct FaultEntry: DoorAnswer {
    let id: String
    let title: String
    let words: String
    let owner: String?
    let tap: String?
    let nextCall: JSONValue?
    let page: String?
    let since: String?

    init(_ fault: Fault) {
        id = fault.id
        title = fault.title
        words = fault.words
        owner = fault.owner
        tap = fault.tap
        nextCall = fault.nextCall
        page = fault.page
        since = fault.since.map { NativeTimestampFormat.plainZulu($0) }
    }
}

struct BackupReading: DoorAnswer {
    let status: String
    var lastCheckAt: String?
    var lastCaptureCompletedAt: String?
    var lastError: String?
    var lastSkip: String?
    var lastCopy: String?
    var capturedAt: String?
    var standing: String?
    var verifiedThisLaunch: Bool?
    var identityChangedSinceCapture: Bool?
}
