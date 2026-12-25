import PersistenceCore
// Blueprint: | `ResultPage.swift` | What reading a retained result answers: its whole value, one page, the lines that match, or the chosen paths |

struct ResultPage: DoorAnswer {
    let resultHandle: String?
    let value: JSONValue?
    let content: JSONValue?
    let sections: JSONValue?
    let matches: JSONValue?
    let selected: JSONValue?
    let page: Int?
    let nextPage: Int?
    let pageCount: Int?
    let pagesRead: Int?
    let hasMore: Bool?
    let readingComplete: Bool?
    let query: String?
    let queryReadAs: JSONValue?
    let sectionCount: Int?
    let searchedSections: Int?
    let matchingSections: Int?
    let displayedSections: Int?
    let displayedMatches: Int?
    let remainingSections: Int?
    let sourceCall: JSONValue?
    let tool: String?
    let action: String?
    let version: JSONValue?
    let recoveryOnly: Bool?
    let verificationScope: String?
    let originalResultClass: String?
    let originalStatus: String?
    let originalBytes: Int?
    let originalCharacters: Int?
    let rawPageCount: Int?
    let rawFirstPage: Int?
    let rawLastPage: Int?
    let pageBytes: Int?
    let unit: String?
    let pageAsked: Int?
    let pageNote: String?
    let textPreviews: JSONValue?
    let steps: JSONValue?
    let stepReadback: JSONValue?
    let selectedBytes: Int?
    let selectMissing: JSONValue?
    let observations: JSONValue?
    let observationIndex: JSONValue?
    let retentionDetail: String?
    let receiptID: String?
    let fields: JSONValue?
    let partial: Bool?
    let `repeat`: JSONValue?
    let repeatNote: String?
}
