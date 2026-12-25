import Foundation
import Synchronization
// Blueprint: | `SeenPieces.swift` | The version of each Make piece this turn read or made last, which is what its next change stands on, else the one it was handed; `make.add` and `make.remove` are held to it, so a version the user changed by hand is never covered unseen |

final class SeenPieces: TurnPart, Sendable {
    static let unset: SeenPieces? = nil
    private let versions = Mutex<[String: Int]>([:])

    func see(_ ref: String, version: Int) { versions.withLock { $0[ref] = version } }
    func version(of ref: String) -> Int? { versions.withLock { $0[ref] } }
}

extension Turn {
    package func seePiece(_ ref: String, version: Int) { self[SeenPieces.self]?.see(ref, version: version) }
    package func seenPiece(_ ref: String) -> Int? { self[SeenPieces.self]?.version(of: ref) }
}
