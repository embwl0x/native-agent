// Blueprint: | `OwnControlName.swift` | `OwnControlName`: the spoken names of the app's own controls the agent may ring by name, matched without case |

public enum OwnControlName: String, Codable, Sendable, CaseIterable {
    case send, stop, attach, voice, context, model, thinking, trust, fold, places, view
    case newChat = "new chat"
    case paneSend = "pane send"
    case paneKeep = "pane keep"
    case paneOut = "pane take out"
    case paneClose = "pane close"

    public static let absentCode = "own_control_absent"

    public init?(spoken: String) {
        self.init(rawValue: spoken.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    public static var spokenList: String {
        allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
    }

    public static func lever(_ id: String) -> OwnControlName? {
        switch id {
        case "pane.send": .paneSend
        case "pane.keep": .paneKeep
        case "pane.out": .paneOut
        case "pane.close": .paneClose
        default: nil
        }
    }
}
