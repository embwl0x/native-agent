import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacControlAnswers.swift` | What the Mac's own controls answer: an app's menus, a pressed command, the clipboard, the volume and a document's text |

package struct MacAppSeen: Codable, Sendable {
    let name: String
    let bundleId: String?
    let pid: Int
    let dockApp: Bool

    init(_ app: MacAXAppInfo) {
        name = app.name
        bundleId = app.bundleIdentifier
        pid = Int(app.processIdentifier)
        dockApp = app.isDockApp
    }
}

package struct MenuCommand: Codable, Sendable {
    let path: JSONValue
    var enabled: Bool?
    var opensSubmenu: Bool?
    var shortcut: String?
    var chord: String?
    var attributeGaps: [String]?
}

package struct MenuListing: DoorAnswer {
    var app: MacAppSeen?
    var found: [MenuCommand]?
    var foundCount: Int?
    var paths: [MenuCommand]
    let count: Int
    let truncated: Bool
    var partial: Bool?
    var incomplete: Bool?
    let maxDepth: Int
    var enabledState: String?
    var attributeGaps: [String]?
}

package struct SavedFile: Codable, Sendable {
    let path: String?
    let written: Bool
    var requestedFolder: String?
    var folderMatches: Bool?
}

package struct MenuPressed: DoorAnswer {
    let path: JSONValue
    let app: MacAppSeen
    var pressed: Bool?
    var opensSubmenu: Bool?
    var savedFile: SavedFile?
    var notifications: [String]?
    var came: String?
    var text: String?
}

package struct RedactedRow: Codable, Sendable {
    let line: Int
    let reason: String
}

package struct ClipboardType: Codable, Sendable {
    let type: String
    let bytes: Int?
}

package struct ClipboardContents: DoorAnswer {
    var text: String?
    var note: String?
    var chars: Int
    var truncated: Bool
    var returnedChars: Int?
    var hasText: Bool
    let types: [ClipboardType]
    let hasNonText: Bool
    var metadataOnly: Bool?
    var redactions: [RedactedRow]?
    let changeCount: Int
}

package struct ClipboardWritten: DoorAnswer {
    let chars: Int
    let verified: Bool
    let changeCount: Int?
}

package struct VolumeLevel: DoorAnswer {
    let level: Int
    let muted: Bool
}

package struct DocumentText: DoorAnswer {
    var text: String
    let source: String
    var path: String?
    var app: MacAppSeen?
    var message: String?
    var truncated: Bool
    var truncationReason: String?
    var reachedEnd: Bool?
    var chars: Int
    var partial: Bool?
    var documentPages: Int?
    var pageReadings: [String]?
    var incompleteFromPage: Int?
    var pagesWithoutText: [Int]?
    var startedBelowBeginning: Bool?
    var scrollable: Bool?
    var scrollRestored: Bool?
    var timedOut: Bool?
    var gaps: Bool?
    var gapNote: String?
    var containerRole: String?
    var frames: Int?
    var scrollSteps: Int?
    var redacted: Bool?
    var redactions: [RedactedRow]?
}

extension DocumentText {
    init(_ document: MacDocumentRead.Extracted, redaction: MacClipboardRead.Redaction, path: String) {
        self.init(text: redaction.text, source: "file", path: path, truncated: document.truncated, chars: redaction.text.count)
        if let pages = document.pages {
            documentPages = pages
            pageReadings = document.pageReadings.map { $0.gap ?? $0.source }
            incompleteFromPage = document.incompleteFromPage
            if document.truncated {
                partial = true
                message = "Only part of the PDF text was recovered. See page_readings for coverage."
            }
        }
        if !document.pagesWithoutText.isEmpty { pagesWithoutText = document.pagesWithoutText }
        redact(redaction)
    }

    mutating func redact(_ redaction: MacClipboardRead.Redaction) {
        guard redaction.didRedact else { return }
        redacted = true
        redactions = redaction.rows
    }
}

extension MacClipboardRead.Redaction {
    var rows: [RedactedRow] { redactedLines.map { RedactedRow(line: $0.line, reason: $0.reason) } }
}

extension MacControlResult {
    init(_ answer: some DoorAnswer, action: String, durationMs: Int, _ receipt: [String: JSONValue] = [:]) {
        let output: [String: JSONValue], unwritten: String?
        do {
            output = try answer.fields().merging(receipt) { _, new in new }
            unwritten = nil
        } catch {
            output = ["effects": .string("unknown"), "message": .string("The action's answer could not be written: \(error.localizedDescription)")]
            unwritten = "answer_unwritable"
        }
        self.init(ok: unwritten == nil, action: action, output: .object(output), error: unwritten, durationMs: durationMs)
    }
}
