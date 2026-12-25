import Foundation
import SenseCore
// Blueprint: | `BodyCommands+Making.swift` | Which of a conversation's commands made a file: the one that was running as the file was last written, the one that names it when several were; and the files its own words name, as they stood when it ended, or those words themselves when it names none; known for as long as the app runs |

extension BodyCommands {
    struct Ran: Sendable {
        let id: String
        let session: String?
        let root: URL
        let words: String
        let paths: ActThings.Paths
        let began: Date
        var ended: Date?

        func names(_ file: URL) -> Bool { paths.files.contains(file.standardizedFileURL.path) }

        func files(besides made: URL) -> [URL] {
            paths.files.sorted().compactMap { path in
                let file = URL(fileURLWithPath: path)
                guard file.path != made.standardizedFileURL.path,
                      let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]), values.isRegularFile == true,
                      let changed = values.contentModificationDate, changed <= ended ?? .distantFuture else { return nil }
                return file
            }
        }
    }

    private static let most = 400
    private static let slack = 0.05

    func began(_ command: Ran) {
        ran.append(command)
        if ran.count > Self.most, let old = ran.firstIndex(where: { $0.ended != nil }) { ran.remove(at: old) }
    }

    func ended(_ id: String) {
        if let index = ran.lastIndex(where: { $0.id == id }) { ran[index].ended = Date() }
    }

    func making(_ file: URL, in session: String, dataRoot: URL) -> (isMade: Bool, by: Ran?) {
        guard let came = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return (false, nil) }
        let running = ran.filter {
            $0.session == session && $0.root == dataRoot && $0.began.addingTimeInterval(-Self.slack) <= came
                && came <= ($0.ended ?? Date()).addingTimeInterval(Self.slack)
        }
        return (!running.isEmpty, running.last { $0.names(file) } ?? (running.count == 1 ? running[0] : nil))
    }
}
