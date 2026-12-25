import MacNerves
import PersistenceCore
// Blueprint: | `BrowserRead.swift` | `BrowserRead`: a page opened, read or pictured in the agent's own browser; `BrowserStatus`: that browser and its runs |

struct BrowserRead: DoorAnswer {
    let url: String?
    let requestedUrl: String?
    let title: String?
    let page: JSONValue?
    let sensePage: String?
    let text: String?
    let textPreview: String?
    let textChars: Int64?
    let textPath: String?
    let links: [BrowserLink]?
    let linkCount: Int64?
    let linksPath: String?
    let picture: PictureFile?
    let readbackNote: String?
    let detail: String?
    let httpStatus: Int64?
    let readFailures: JSONValue?
    let textPersistenceError: String?
    let screenshotPersistenceError: String?
    let outcomeKind: String?
    let runId: String?
    let approvalId: String?
    let dryRun: Bool?
    let hasMore: Bool?
    let truncated: Bool?
    let bytes: Int64?
    let sourceBytes: Int64?
    let next: JSONValue?
    let senseMore: String?
    let sensePlace: String?
    let senseGrowth: String?
    let senseProvenance: String?

    init(_ told: BrowserSaid) {
        let source = told.said("source_receipt"), shot = told.said("screenshot_receipt")
        let visit = BrowserVisit(told)
        url = visit.url
        requestedUrl = visit.requestedUrl
        title = visit.title
        page = told["page"]
        sensePage = told.text("sense_page")
        text = told.text("text")
        textPreview = told.text("text_preview") ?? source.text("text_preview")
        textChars = told.whole("text_chars") ?? source.whole("text_chars")
        textPath = told.text("text_path") ?? source.text("text_path")
        links = (told.rows("links_preview") ?? source.rows("links_preview"))?.compactMap { link in
            link.text("url").map { BrowserLink(url: $0, text: link.text("text") ?? "") }
        }
        linkCount = told.whole("link_count") ?? source.whole("link_count")
        linksPath = told.text("links_path") ?? source.text("links_path")
        picture = (told.text("png_path") ?? shot.text("png_path")).map { path in
            PictureFile(path: path, mime: "image/png", byteSize: shot.whole("bytes").map { Int($0) },
                        shown: shot.flag("shown_to_model").map { ($0, shot.text("vision_note") ?? "") })
        }
        readbackNote = told.text("readback_note")
        detail = told.text("detail")
        httpStatus = source.whole("http_status")
        readFailures = source["read_failures"]
        textPersistenceError = source.text("text_persistence_error")
        screenshotPersistenceError = source.text("screenshot_persistence_error")
        outcomeKind = source.text("outcome_kind")
        runId = told.text("id")
        approvalId = told.text("approval_id")
        dryRun = told.flag("dry_run")
        hasMore = told.flag("has_more")
        truncated = told.flag("truncated")
        bytes = told.whole("bytes")
        sourceBytes = told.whole("source_bytes")
        next = told["next"]
        senseMore = told.text("sense_more")
        sensePlace = told.text("sense_place")
        senseGrowth = told.text("sense_growth")
        senseProvenance = told.text("sense_provenance")
    }
}

struct BrowserVisit: DoorAnswer {
    let runId: String?
    let url: String?
    let requestedUrl: String?
    let title: String?
    let status: String?
    let at: String?
    let httpStatus: Int64?
    let detail: String?

    init(_ told: BrowserSaid) {
        let source = told.said("source_receipt")
        runId = told.text("id")
        let requested = told.text("url")
        let observed = source["ipc_url"]?.nonemptyString
        url = observed ?? requested
        requestedUrl = observed != nil && observed != requested ? requested : nil
        title = observed != nil ? source.text("ipc_title") : (runId == nil ? told.text("title") : nil)
        status = told.text("status")
        at = told.text("created_at")
        httpStatus = source.whole("http_status")
        detail = source.text("open_error")
    }
}

struct BrowserStatus: DoorAnswer {
    let currentUrl: String?
    let readable: Bool?
    let readNote: String?
    let urlScheme: String?
    let activeRuns: [BrowserVisit]?
    let latestRun: BrowserVisit?
    let receiptCount: Int64?
    let recoveryIssue: String?
    let admissionIssues: JSONValue?
    let unavailableRuns: JSONValue?
    let sourcePath: String?
    let screenshotPath: String?
    let createdAt: String?

    init(_ told: BrowserSaid) {
        currentUrl = told.text("current_url")
        readable = told.said("readable").flag("browser.text")
        readNote = told.text("read_note")
        urlScheme = told.text("url_scheme")
        activeRuns = told.rows("active_runs")?.map { BrowserVisit($0) }
        latestRun = told["latest_receipt"] == nil ? nil : BrowserVisit(told.said("latest_receipt"))
        receiptCount = told.whole("receipt_count")
        recoveryIssue = told.text("recovery_issue")
        admissionIssues = told["admission_issues"]
        unavailableRuns = told["unavailable_runs"]
        sourcePath = told.text("source_path")
        screenshotPath = told.text("screenshot_path")
        createdAt = told.text("created_at")
    }
}
