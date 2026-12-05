import Foundation
import MacNerves
import Synchronization
// Blueprint: | `JobDoorArtifacts.swift` | Changed-file discovery and inventory for a job deliverable. |

enum JobDoorArtifacts {
    static let limit = 256
    static let walkLimit = 200_000

    struct Found: Sendable {
        let files: [URL]
        let gap: String?
    }

    /// In a repo, what git counts as changed or new and was written since the start (ignored files are not work); elsewhere every regular file written
    /// since. Newest first, at most `limit`.
    static func changed(in folder: URL, since: Date) async throws -> Found {
        let candidates: [URL]
        var gaps: [String] = []
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) {
            let ran = try await ProcessExecution().run(executable: "/usr/bin/git",
                arguments: ["-c", "core.fsmonitor=", "-c", "core.hooksPath=/dev/null", "-C", folder.path,
                            "status", "--porcelain=v1", "-z", "--untracked-files=all", "--no-renames", "--ignore-submodules=all"],
                currentDirectory: folder, environment: nil, standardInput: nil, timeoutSeconds: nil, outputByteLimit: 8 * 1_048_576)
            guard ran.exitCode == 0, !ran.timedOut, !ran.stdoutTruncated else {
                throw JobDoorFailure("git status in \(folder.path) did not answer (exit \(ran.exitCode)): \(ran.stderr.prefix(300))")
            }
            candidates = ran.stdout.split(separator: "\0").compactMap { entry in
                guard entry.count > 3 else { gaps.append("git status returned an incomplete entry"); return nil }
                // A deleted path is work, but only a file that remains (including either side of a delete conflict) is inventoried.
                let url = folder.appendingPathComponent(String(entry.dropFirst(3)))
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            }
        } else {
            let walked = try walk(folder)
            candidates = walked.found
            gaps += walked.gaps
        }
        var dated: [(URL, Date)] = []
        for url in candidates {
            let values: URLResourceValues
            do { values = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]) }
            catch { gaps.append("\(url.path): \(error.localizedDescription)"); continue }
            guard let regular = values.isRegularFile else { gaps.append("\(url.path): file kind is unavailable"); continue }
            guard regular else { continue }
            guard let modified = values.contentModificationDate else {
                gaps.append("\(url.path): modification date is unavailable")
                continue
            }
            guard modified >= since else { continue }
            dated.append((url, modified))
        }
        dated.sort { $0.1 > $1.1 }
        if dated.count > limit { gaps.append("\(dated.count) files changed; the \(limit) newest came back") }
        return Found(files: dated.prefix(limit).map(\.0), gap: gaps.isEmpty ? nil : gaps.joined(separator: "; "))
    }

    /// Every entry under a folder that is not a repo, past nothing but `.git`. Synchronous: the directory enumerator is not for async contexts.
    static func walk(_ folder: URL) throws -> (found: [URL], gaps: [String]) {
        let unreadable = Mutex<[String]>([])
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [], errorHandler: { url, error in
                unreadable.withLock { $0.append("\(url.path): \(error.localizedDescription)") }
                return true
            }) else {
            throw JobDoorFailure("\(folder.path) could not be read")
        }
        var seen = 0, found: [URL] = [], gaps: [String] = []
        for case let url as URL in walk {
            seen += 1
            if seen > walkLimit { gaps.append("only the first \(walkLimit) entries of the folder were looked at"); break }
            if url.lastPathComponent == ".git" { walk.skipDescendants(); continue }
            found.append(url)
        }
        gaps += unreadable.withLock { $0 }
        return (found, gaps)
    }

    static func deliverable(_ job: JobStart, since: Date, report: String?, model: String?) async throws -> JobDeliverable {
        guard let folder = job.folder else { return JobDeliverable(artifacts: [], report: report, model: model) }
        let found = try await changed(in: folder, since: since)
        let failure = found.gap.map { "Artifact inventory in \(folder.path) is incomplete: \($0)." }
        return JobDeliverable(artifacts: found.files, report: report, model: model, inventoryFailure: failure)
    }
}
