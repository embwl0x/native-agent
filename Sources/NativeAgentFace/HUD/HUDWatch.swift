import Foundation
import NativeAgentShared
// Blueprint: | `HUDWatch.swift` | `HUDWatch`, one view resting in the card (its page, and whether its slot has said it rests there), `HUDWatched`, what the card reads of it (its showing, title, line and where it stands), and `HUDVisit`, the one view out of the card at a time: opened by the user, the showing its window draws, the tone that showing came out for (none until its line is read), and whether the user has taken it to stay |

struct HUDWatch: Equatable {
    let page: String
    var seated = false
}

struct HUDWatched: Hashable, Sendable {
    let showing: String
    let title: String
    let line: ViewLine
    let host: ViewHost?
    var readable = true

    init?(_ snapshot: PartFaceSnapshot?) {
        guard let snapshot, let showing = snapshot.version, let line = snapshot.line else { return nil }
        readable = snapshot.status == .ready && snapshot.error == nil
        self.showing = showing
        self.line = line
        host = snapshot.host
        title = ViewLevers(snapshot.levers ?? []).title ?? snapshot.face?.title ?? "View"
    }
}

struct HUDVisit: Equatable {
    let id = UUID()
    let page: String
    var showing: String
    var tone: PartFace.Tone?
    var taken = false
}

extension PartFace.Tone {
    var turns: Bool { self == .attention || self == .failed }
}
