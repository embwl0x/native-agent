import AppKit
import Foundation
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `MacOpening.swift` | The window's one way to hand a file or a link to macOS: an open macOS declines is an error the caller says; a file that is gone is said so, and one that would run is shown in Finder instead |

@MainActor enum MacOpening {
    static func open(path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            throw PartCallError(code: "file_gone", message: "\u{201C}" + url.lastPathComponent + "\u{201D} isn\u{2019}t there any more.")
        }
        let kind = try url.resourceValues(forKeys: [.contentTypeKey]).contentType
        if let kind, [UTType.application, .executable, .shellScript].contains(where: { kind.conforms(to: $0) }) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else { try open(url) }
    }

    static func open(_ url: URL) throws {
        guard NSWorkspace.shared.open(url) else {
            throw PartCallError(code: "open_declined", message: url.isFileURL
                ? "macOS did not open \u{201C}" + url.lastPathComponent + "\u{201D}. No app on this Mac took it."
                : "macOS did not open this link. No app on this Mac took it.")
        }
    }
}
