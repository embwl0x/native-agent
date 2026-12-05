import Foundation
// Blueprint: | `BrowserLink.swift` | Browser link URL and visible text evidence |

public struct BrowserLink: Codable, Sendable, Hashable {
    public let url: String
    public let text: String
    public init(url: String, text: String) {
        self.url = url
        self.text = text
    }
}
