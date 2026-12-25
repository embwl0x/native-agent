import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `JobDoorBroker.swift` | Job permission requests resolved through checked envelopes, agent Trust and user approval |

struct JobAsk: Sendable {
    enum Kind: String, Sendable { case read, write, network, other }
    let kind: Kind
    let paths: [String]
    let title: String
    let request: JSONValue
}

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

    static func inside(_ path: String, folder: String, cwd: URL) throws -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        var url = (expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : cwd.appendingPathComponent(expanded)).standardizedFileURL
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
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

    static func verdict(_ ask: JobAsk, job: JobStart, cwd: URL, out: JobDoorOut, run: JobDoorRun, dataRoot: URL) async
        -> AgentACPClient.PermissionVerdict {
        do {
            if try within(ask, job.envelope, cwd: cwd) { return (true, nil) }
        } catch {
            run.fail(JobDoorFailure("Its permission boundary could not be checked: \(error.localizedDescription)."))
            return (false, nil)
        }
        if PeerTrust.ownerTrusts("peer:" + job.contact.id, dataRoot: dataRoot) { return (true, nil) }
        let id = "ask-" + UUID().uuidString.lowercased(), title = String(ask.title.prefix(300))
        defer { out.answered(id) }
        let verdict: AgentACPClient.PermissionVerdict
        do {
            verdict = try await AgentACPApproval.job(ask.request, asking: title, peer: job.contact, job: job.job,
                                                     commission: job.commission, inbox: ApprovalInbox(root: dataRoot)) { card in
                out.ask(JobPermissionRequest(id: id, title: title, subject: ask.paths.first, asks: .user,
                                             how: "The user answers its card.", card: card, theirs: [.title, .subject]))
            }
        } catch {
            if error is CancellationError, Task.isCancelled { return (false, nil) }
            run.fail(JobDoorFailure("Its permission card could not be filed: \(error.localizedDescription)."))
            return (false, nil)
        }
        out.send(.working(note: (verdict.allowed ? "You allowed, once: " : "You declined: ") + String(ask.title.prefix(200)), theirs: true))
        return verdict
    }
}
