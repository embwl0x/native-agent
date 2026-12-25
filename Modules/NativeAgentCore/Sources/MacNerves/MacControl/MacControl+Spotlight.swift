import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MacControl+Spotlight.swift` | Bounded Spotlight file search and partial-result receipts |

package struct FoundFiles: DoorAnswer {
    package let files: [FileEntry]
    package let count: Int
    package var partial: Bool?
    package var lever: String?
}

extension MacControl {
    func handleSpotlight(_ body: [String: JSONValue], reach: Reach) async throws -> MacControlResult {
        let query = body["query"]?.stringValue ?? body["q"]?.stringValue ?? ""
        if query.isEmpty {
            throw MacControlError.missingField("query")
        }
        let limit = reach.rows(body["limit"]?.integerValue.flatMap(Int.init(exactly:)), usual: 10, most: 200)
        let started = now()
        let roots = [NSHomeDirectory(), "/Applications", "/System/Applications"]
        let scopes = roots.flatMap { ["-onlyin", $0] }
        let result = try await processAdapter.run(executable: "/usr/bin/mdfind", arguments: ["-0"] + scopes + [query], currentDirectory: nil,
                                                 environment: nil, standardInput: nil, timeoutSeconds: nil)
        var partial = result.stdoutTruncated
        var files: [FileEntry] = []
        var remaining = result.stdout[...]
        while files.count < limit, let end = remaining.firstIndex(of: "\0") {
            try Task.checkCancellation()
            let path = String(remaining[..<end])
            remaining = remaining[remaining.index(after: end)...]
            guard !path.isEmpty, MacControlSensitivePathFence.reason(forPath: path) == nil else { continue }
            let url = URL(fileURLWithPath: path)
            let read: URLResourceValues
            do { read = try url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .addedToDirectoryDateKey]) }
            catch { partial = true; continue }
            files.append(FileEntry(url, isDirectory: read.isDirectory == true,
                modifiedAt: read.contentModificationDate.map(NativeTimestampFormat.plainZulu),
                addedAt: read.addedToDirectoryDate.map(NativeTimestampFormat.plainZulu)))
        }
        var found = FoundFiles(files: files, count: files.count)
        if partial || !remaining.isEmpty {
            found.partial = true
            found.lever = "I found only part of the results in home and Applications. Narrow the name or list the folder."
        } else if files.isEmpty, result.exitCode == 0, !result.timedOut {
            found.lever = "No indexed matches in home or Applications. For shared files, list the mounted drive or cloud folder."
        }
        return MacControlResult(
            ok: result.exitCode == 0 && !result.timedOut,
            action: "spotlight",
            output: .object(try found.fields()),
            error: result.exitCode == 0 && !result.timedOut ? nil : "mdfind exit \(result.exitCode) stderr=\(result.stderr.prefix(200))",
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }
}
