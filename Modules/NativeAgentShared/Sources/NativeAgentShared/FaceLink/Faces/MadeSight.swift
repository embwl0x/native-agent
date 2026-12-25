// Blueprint: | `MadeSight.swift` | A made piece asked for in the window (`MadeAsk`: one version, or none to follow the newest), and what the open piece says stands there (`MadeSight`: the version picked, if any, the one shown, the newest, and whether it is drawing, shown, failed, gone or no piece, with whose pick it is) |

public struct MadeAsk: Codable, Sendable, Equatable {
    public var version: String?
    public init(version: String?) { self.version = version }
}

public struct MadeSight: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case drawing, shown, failed, gone, missing }

    public var reference: String
    public var pick: String?
    public var version: String?
    public var newest: String?
    public var state: State
    public var cause: String?
    public var userPicked = false
    public init(reference: String, pick: String?, version: String?, newest: String?, state: State, cause: String? = nil) {
        self.reference = reference
        self.pick = pick
        self.version = version
        self.newest = newest
        self.state = state
        self.cause = cause
    }

    public func words(asked: MadeAsk?) -> String {
        var stands = ""
        if userPicked, let pick {
            stands = " The user picked version \(pick), and that stands"
            if asked?.version != pick { stands += " over what you asked, " + (asked?.version.map { "version " + $0 } ?? "the newest") }
            stands += "."
        }
        let last = newest.map { "; the newest is version \($0)." } ?? "."
        switch state {
        case .shown:
            return "The window shows \(reference) at version \(version ?? "")" + (version == newest ? ", the newest." : last) + stands
        case .failed:
            let at = version.map { " at version " + $0 } ?? ""
            return "The window opened \(reference)\(at) and could not draw it: \(cause ?? "it gave no reason")" + stands
        case .gone: return "Version \(pick ?? "") of \(reference) is gone from the window" + last + stands
        case .missing: return "\(reference) is gone: Make holds it no longer, so the window shows nothing of it."
        case .drawing: return "The window is still drawing \(reference)."
        }
    }
}
