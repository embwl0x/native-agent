import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `JobDoorBroker.swift` | Job permission request classification and envelope or approval resolution. |

struct JobAsk: Sendable {
    enum Kind: String, Sendable { case read, write, network, other }
    let kind: Kind
    let paths: [String]
    let title: String
    let request: JSONValue
}

/// The agent's one permission brain for organs: a request inside the job's envelope is answered at once; anything outside it becomes a card for the user,
/// whatever the contact's trust or the Mac's posture.
enum JobDoorBroker {
    static func within(_ ask: JobAsk, _ envelope: AgentJob.Envelope, cwd: URL) throws -> Bool {
        switch ask.kind {
        case .read: return true
        case .network: return envelope.network
        case .other: return false
        case .write:
            guard envelope.writes, let folder = envelope.folder, !ask.paths.isEmpty else { return false }
            return try ask.paths.allSatisfy { try inside($0, folder: folder, cwd: cwd) }
        }
    }

    /// Inside the folder after symlinks: a link inside the folder that leads out is outside. A repo's `.git` is not the job's to write: its hooks and
    /// config would run in the agent's hands later.
    static func inside(_ path: String, folder: String, cwd: URL) throws -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        var url = (expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : cwd.appendingPathComponent(expanded)).standardizedFileURL
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            // A dangling link names where the write lands: judge that place, once (a link to another dangling link goes to the user).
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
                let landing = (target.hasPrefix("/") ? URL(fileURLWithPath: target)
                    : url.deletingLastPathComponent().appendingPathComponent(target)).standardizedFileURL
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: landing.path)) != nil { return false }
                return try inside((landing.path as NSString).appendingPathComponent(tail.joined(separator: "/")), folder: folder, cwd: cwd)
            }
            tail.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        let resolved = tail.reduce(url.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.path
        guard resolved == folder || resolved.hasPrefix(folder + "/") else { return false }
        let root = URL(fileURLWithPath: folder)
        if try SenseSandboxProfile.containsResolved(URL(fileURLWithPath: resolved),
            roots: [root.appendingPathComponent(".git")]) { return false }
        guard let caseSensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames else {
            throw JobDoorFailure("The job folder's case-sensitivity could not be read.")
        }
        let options: String.CompareOptions = caseSensitive ? [.literal] : [.literal, .caseInsensitive]
        let git = folder + "/.git"
        return resolved.compare(git, options: options) != .orderedSame
            && resolved.range(of: git + "/", options: options.union(.anchored)) == nil
    }

    /// The organ waits while the user decides; the job reads needs_you until then. A card that cannot be filed declines the request and says why.
    static func answer(_ ask: JobAsk, job: JobStart, record: JobDoors.Record, cwd: URL, out: JobDoorOut, dataRoot: URL) async -> Bool {
        do {
            if try within(ask, job.envelope, cwd: cwd) { return true }
        } catch {
            out.fail(JobDoorFailure("Its permission boundary could not be checked: \(error.localizedDescription)."))
            return false
        }
        out.send(.needsYou(JobPermissionRequest(id: "ask-" + UUID().uuidString.lowercased(), title: String(ask.title.prefix(300)),
                                                subject: ask.paths.first)))
        let allowed: Bool
        do {
            allowed = try await AgentACPApproval.job(ask.request, asking: String(ask.title.prefix(300)), peer: job.contact, job: job.job,
                                                     commission: record.commission, inbox: SwiftNativeApprovalInbox(root: dataRoot))
        } catch {
            if error is CancellationError, Task.isCancelled { return false }
            out.fail(JobDoorFailure("Its permission card could not be filed: \(error.localizedDescription)."))
            return false
        }
        out.send(.working(note: (allowed ? "You allowed, once: " : "You declined: ") + String(ask.title.prefix(200))))
        return allowed
    }
}
