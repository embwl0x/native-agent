import Foundation
// Blueprint: | `MakeShelfFace.swift` | Make versions, the tries kept beside them that were never shown, and inventory reading state, and the pieces themselves, each by its newest version, newest first |

public struct MakeShelfFace: FaceValue {
    public var versions: [FaceMakeVersion]
    public var tries: [FaceMakeVersion]?
    public var newest: String?
    public var state: FaceReadState
    public var incomplete: [String: WireFailure]?
    public init(versions: [FaceMakeVersion], tries: [FaceMakeVersion]? = nil, newest: String?, state: FaceReadState, incomplete: [String: WireFailure]? = nil) {
        self.versions = versions
        self.tries = tries
        self.newest = newest
        self.state = state
        self.incomplete = incomplete
    }

    public static func unread(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "I couldn’t read one saved item in Make." : "I couldn’t read \(count) saved items in Make."
    }

    public var all: [FaceMakeVersion] { versions + (tries ?? []) }

    public var pieces: [FaceMakeVersion] {
        var newest: [String: FaceMakeVersion] = [:]
        for version in versions { newest[version.reference] = version }
        return newest.values.sorted {
            let left = $0.date ?? .distantPast, right = $1.date ?? .distantPast
            return left == right ? $0.reference > $1.reference : left > right
        }
    }
}
