import Foundation
// Blueprint: | `TranscriptReaderGeometry.swift` | Reader viewport dimensions and content position |

public struct TranscriptReaderGeometry: Codable, Sendable, Equatable {
    public var reader: UUID
    public var width: Double
    public var scale: Double
    public var viewportHeight: Double
    public var viewport: Set<String>
    public init(reader: UUID, width: Double, scale: Double, viewportHeight: Double, viewport: Set<String> = []) {
        self.reader = reader
        self.width = width
        self.scale = scale
        self.viewportHeight = viewportHeight
        self.viewport = viewport
    }
}
