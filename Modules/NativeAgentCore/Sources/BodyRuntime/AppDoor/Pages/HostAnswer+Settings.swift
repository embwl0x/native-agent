import DeskCore
import PersistenceCore
// Blueprint: | `HostAnswer+Settings.swift` | What the app's own buttons for history, quiet hours, exports and support answer |

public struct HostRemoval: DoorAnswer {
    public let detail: String
    public let removedRows: Int

    public init(_ detail: String, removedRows: Int) {
        self.detail = detail
        self.removedRows = removedRows
    }
}

public struct QuietHoursAnswer: DoorAnswer {
    public let detail: String
    public let set: Bool
    public let start: Int?
    public let end: Int?

    public init(_ detail: String, start: Int? = nil, end: Int? = nil) {
        self.detail = detail
        set = start != nil
        self.start = start
        self.end = end
    }
}

public struct ExportAnswer: DoorAnswer {
    public let path: String
    public let id: String
    public let sizeBytes: Int
    public let detail: String

    public init(_ export: ProductionExport, detail: String) {
        path = export.path
        id = export.id
        sizeBytes = export.sizeBytes ?? 0
        self.detail = detail
    }
}

public struct SupportReportAnswer: DoorAnswer {
    public let detail: String
    public let app: String
    public let version: String
    public let doctorStatus: String?
    public let generatedAt: String

    public init(_ report: SupportDiagnostics, detail: String) {
        self.detail = detail
        app = report.app
        version = report.version
        doctorStatus = report.doctorStatus
        generatedAt = report.generatedAt
    }
}
