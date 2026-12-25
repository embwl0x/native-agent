import PersistenceCore
// Blueprint: | `ChromePage.swift` | `ChromePage`: one read or look of a Chrome tab: its text or its picture, and what of it is still unread |

struct ChromePage: DoorAnswer {
    let text: String?
    let sensePage: String?
    let url: String?
    let title: String?
    let tabId: Int64?
    let userSequence: Int64?
    let snapshotId: String?
    let capturedAt: String?
    let hasMore: Bool?
    let next: JSONValue?
    let stillArriving: String?
    let find: JSONValue?
    let nodeCount: Int64?
    let gaps: JSONValue?
    let truncated: Bool?
    let truncationReasons: [String]?
    let pageMoved: Bool?
    let elementMore: JSONValue?
    let rendering: JSONValue?
    let access: JSONValue?
    let version: String?
    let bytes: Int64?
    let sourceBytes: Int64?
    let readMode: String?
    let reading: JSONValue?
    let note: String?
    let name: String?
    let type: String?
    let imagePixels: Bool?
    let width: Int64?
    let height: Int64?
    let sourceWidth: Int64?
    let sourceHeight: Int64?
    let document: JSONValue?
    let chromeViewVerified: Bool?
    let cleanupError: JSONValue?
    let message: String?
    let detail: JSONValue?
    let senseMore: String?
    let sensePlace: String?
    let senseGrowth: String?
    let senseProvenance: String?
    let tabLeftOpen: Int64?
    let tabClosed: Bool?
    let tabCloseError: String?

    init(_ told: BrowserSaid) {
        text = told.text("text") ?? told.text("raw")
        sensePage = told.text("sense_page")
        url = told.text("url")
        title = told.text("title")
        tabId = told.whole("tab_id")
        userSequence = told.whole("user_sequence")
        snapshotId = told.text("snapshot_id")
        capturedAt = told.text("captured_at")
        hasMore = told.flag("has_more")
        next = told["next"]
        stillArriving = told.text("still_arriving")
        find = told["find"]
        nodeCount = told.whole("node_count")
        gaps = told["gaps"]
        truncated = told.flag("truncated")
        truncationReasons = told.words("truncation_reasons")
        pageMoved = told.flag("page_moved")
        elementMore = told["element_more"]
        rendering = told["rendering"]
        access = told["access"]
        version = told.text("version")
        bytes = told.whole("bytes")
        sourceBytes = told.whole("source_bytes")
        readMode = told.text("read_mode")
        reading = told["reading"]
        note = told.text("note")
        name = told.text("name")
        type = told.text("type")
        imagePixels = told.flag("image_pixels")
        width = told.whole("width")
        height = told.whole("height")
        sourceWidth = told.whole("source_width")
        sourceHeight = told.whole("source_height")
        document = told["document"]
        chromeViewVerified = told.flag("chrome_view_verified")
        cleanupError = told["cleanup_error"]
        message = told.text("message")
        detail = told["detail"]
        senseMore = told.text("sense_more")
        sensePlace = told.text("sense_place")
        senseGrowth = told.text("sense_growth")
        senseProvenance = told.text("sense_provenance")
        tabLeftOpen = told.whole("tab_left_open")
        tabClosed = told.flag("tab_closed")
        tabCloseError = told.text("tab_close_error")
    }
}
