// Blueprint: | `MarkPresentation.swift` | One ring the agent points with: screen rect, label, the app it marks and the agent's name, or one of the app's own controls by name for the window process to find |

public struct MarkPresentation: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var label: String
    public var name: String?
    public var pid: Int32?
    public var own: OwnControlName?
    public init(x: Double, y: Double, w: Double, h: Double, label: String, name: String?, pid: Int32?, own: OwnControlName? = nil) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.label = label
        self.name = name
        self.pid = pid
        self.own = own
    }
}
