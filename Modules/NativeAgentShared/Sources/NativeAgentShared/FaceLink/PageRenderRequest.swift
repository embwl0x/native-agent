import Foundation
// Blueprint: | `PageRenderRequest.swift` | Page raster request, dimensions and barrier |

public struct PageRenderRequest: Codable, Sendable, Equatable {
    public var page: String
    public var tab: String?
    public var width: Double
    public var height: Double
    public var epoch: UUID
    public var barrier: UUID
    public var reader: UUID
    public var workPane: WorkPaneSnapshot?
    public init(page: String, tab: String?, width: Double, height: Double, epoch: UUID, barrier: UUID, reader: UUID,
                workPane: WorkPaneSnapshot? = nil) {
        self.page = page
        self.tab = tab
        self.width = width
        self.height = height
        self.epoch = epoch
        self.barrier = barrier
        self.reader = reader
        self.workPane = workPane
    }
}
