#if os(macOS)
import AppKit
import Foundation
import WebKit
// Blueprint: | `PagePrint.swift` | `PagePrint`: a made page written as a PDF on this region's paper, by the shelf's own rule (no scripts, no network), broken into pages the way the page itself asks, with its colours, nothing shown and no printer used |

public enum PagePrint {
    @concurrent public static func pdf(_ file: URL, folder: URL, title: String) async throws -> Data {
        try await PageSight.alone {
            let page = await DrawnPage()
            _ = try await page.load(file, folder: folder)
            return try await page.printed(on: PaperSize.ours, title: title)
        }
    }
}
#endif
