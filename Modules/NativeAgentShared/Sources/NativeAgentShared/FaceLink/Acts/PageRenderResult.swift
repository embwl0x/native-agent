import Foundation
// Blueprint: | `PageRenderResult.swift` | Raster and barrier acknowledgment |

public struct PageRenderResult: Codable, Sendable, Equatable {
    public var png: Data?
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var epoch: UUID
    public var appliedBarrier: UUID?
    public var failure: WireFailure?
    public init(png: Data?, pixelWidth: Int, pixelHeight: Int, epoch: UUID, appliedBarrier: UUID?, failure: WireFailure?) {
        self.png = png
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.epoch = epoch
        self.appliedBarrier = appliedBarrier
        self.failure = failure
    }
}
