import Foundation
// Blueprint: | `PaneDrawing.swift` | The window's drawing of the agent's pane: its PNG at 2x, the surface and width it was drawn at and where that width came from, where the pane shows now and, for a live pane, the window's presentation of it, and whether its height was cut |

public struct PaneDrawing: Codable, Sendable, Equatable {
    public var png: Data
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var surface: String
    public var width: Double
    public var widthFrom: String
    public var showing: String?
    public var cut: Bool
    public var presentation: PaneRoom.Presentation?
    public init(png: Data, pixelWidth: Int, pixelHeight: Int, surface: String, width: Double, widthFrom: String, showing: String?, cut: Bool,
                presentation: PaneRoom.Presentation? = nil) {
        self.png = png
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.surface = surface
        self.width = width
        self.widthFrom = widthFrom
        self.showing = showing
        self.cut = cut
        self.presentation = presentation
    }
}
