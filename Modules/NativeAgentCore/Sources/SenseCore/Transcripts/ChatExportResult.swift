import Foundation
// Blueprint: | `ChatExportResult.swift` | Transcript export location and counts |

public struct ChatExportResult: Sendable {
    public let url: URL
    public let unavailableImages: [String]

    public init(url: URL, unavailableImages: [String]) {
        self.url = url
        self.unavailableImages = unavailableImages
    }
}
