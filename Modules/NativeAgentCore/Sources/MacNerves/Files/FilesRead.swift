import DeskCore
import Foundation
import Synchronization
// Blueprint: | `FilesRead.swift` | `FilesRead`: the revision at which each conversation last read or wrote a file, taken at the read itself (a command that only names a file moves it on only when the file stood as last read), for as long as the app runs, so a change made since by someone else can be said before the agent writes over it; a file it never read, or read before a restart, says nothing |

package final class FilesRead: Sendable {
    package static let shared = FilesRead()
    private static let most = 4_000
    private let revisions = Mutex<[String: Int64]>([:])

    package func read(_ paths: some Collection<String>, in session: String) {
        let now = paths.compactMap { path in Self.revision(path).map { (Self.key(path, session), $0) } }
        guard !now.isEmpty else { return }
        revisions.withLock { held in
            if held.count > Self.most { held.removeAll() }
            for (key, revision) in now { held[key] = revision }
        }
    }

    package func isAsRead(_ path: String, in session: String) -> Bool {
        revisions.withLock { $0[Self.key(path, session)] }.map { $0 == Self.revision(path) } ?? false
    }

    package func changed(_ path: String, in session: String) -> String? {
        guard let held = revisions.withLock({ $0[Self.key(path, session)] }), let now = Self.revision(path), now != held else { return nil }
        return "\((path as NSString).abbreviatingWithTildeInPath) has changed since you last read it."
    }

    private static func revision(_ path: String) -> Int64? { DeskThing.file(URL(fileURLWithPath: path))?.revision }
    private static func key(_ path: String, _ session: String) -> String { session + "\n" + path }
}
