import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
import SenseCore
// Blueprint: | `AgentJobs+Request.swift` | Checked job place, request envelope and completion requirements. |

extension AgentJobs {
    /// A folder or repo disjoint from the agent's data and credentials, judged by filesystem identity.
    static func place(_ value: JSONValue?, dataRoot: URL) async -> Result<AgentJob.Place?, JobRefusal> {
        guard let value, value != .null else { return .success(nil) }
        guard let raw = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .failure(JobRefusal("where must be a folder's path. Nothing was sent."))
        }
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return .failure(JobRefusal("where must be an absolute path or start with ~. Nothing was sent.")) }
        let folder = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(JobRefusal("\(folder.path) is not a folder on this Mac. Nothing was sent."))
        }
        do {
            let roots = [dataRoot] + MacControlSensitivePathFence.credentialRoots(dataRoot: dataRoot)
            if try SenseSandboxProfile.containsResolved(folder, roots: roots)
                // A protected root is judged where it really lives, so a symlinked ~/.ssh inside the folder still counts.
                || roots.contains(where: { try SenseSandboxProfile.containsResolved($0.resolvingSymlinksInPath(), roots: [folder]) }) {
                return .failure(JobRefusal(
                    "\(folder.path) overlaps your own data or credentials; another agent never works there. Nothing was sent."))
            }
        } catch {
            return .failure(JobRefusal(
                "\(folder.path)'s data and credential boundary could not be checked: \(error.localizedDescription). Nothing was sent."))
        }
        guard !folder.pathComponents.contains(".git") else {
            return .failure(JobRefusal("\(folder.path) is inside Git repository metadata. Nothing was sent."))
        }
        do {
            if try await repositoryMetadata(folder) {
                return .failure(JobRefusal("\(folder.path) is inside Git repository metadata. Nothing was sent."))
            }
        } catch {
            return .failure(JobRefusal("\(folder.path)'s Git metadata boundary could not be checked: \(error.localizedDescription). Nothing was sent."))
        }
        let repo = FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path)
        return .success(.init(kind: repo ? .repo : .folder, path: folder.path))
    }

    /// Writes default to the job's one folder; network defaults off. The agent's posture is the ceiling: below Full Mac the organ has no network.
    static func envelope(_ value: JSONValue?, place: AgentJob.Place?, ceiling: DrivenAgentLaunchPermission,
                         fileAccess: ICloudChatFileAccessPolicy.Ceiling) -> Result<AgentJob.Envelope, JobRefusal> {
        if case .denied(let reason) = ceiling { return .failure(JobRefusal("Driving another agent is not allowed now: \(reason). Nothing was sent.")) }
        let access = fileAccess
        guard access.invalidMode == nil, !access.noPathfulReads else {
            return .failure(JobRefusal("The commissioning turn's fileAccess does not allow a job to read files. Nothing was sent."))
        }
        let fields = value?.objectValue ?? [:]
        guard value == nil || value == .null || value?.objectValue != nil,
              fields.keys.allSatisfy({ ["writes", "network"].contains($0) }),
              fields.values.allSatisfy({ $0.boolValue != nil }) else {
            return .failure(JobRefusal("reach takes {writes: true|false, network: true|false}. Nothing was sent."))
        }
        let writes = fields["writes"]?.boolValue ?? (place != nil && !access.readOnly)
        let network = fields["network"]?.boolValue ?? false
        if writes, access.readOnly { return .failure(JobRefusal("fileAccess=read_only blocks job writes. Nothing was sent.")) }
        if writes, place == nil { return .failure(JobRefusal("writes:true needs where: the one folder it may write in. Nothing was sent.")) }
        if network, ceiling != .fullMac {
            return .failure(JobRefusal("network:true needs Full Mac; below it a job has no network. Nothing was sent."))
        }
        return .success(.init(writes: writes, network: network, folder: place?.path))
    }

    static func done(_ value: JSONValue?, place: AgentJob.Place?) -> Result<AgentJob.Done?, JobRefusal> {
        guard let value, value != .null else { return .success(nil) }
        let shapes = "done takes one of {command:\"<shell, run in where>\"}, {file:\"<path>\"} or {grep:\"<regex>\", in:\"<path>\"}. Nothing was sent."
        guard let fields = value.objectValue, fields.keys.allSatisfy({ ["command", "file", "grep", "in"].contains($0) }),
              fields.values.allSatisfy({ !($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return .failure(JobRefusal(shapes))
        }
        let done = AgentJob.Done(command: fields["command"]?.stringValue, file: fields["file"]?.stringValue,
                                 grep: fields["grep"]?.stringValue, inFile: fields["in"]?.stringValue)
        let forms = [done.command != nil, done.file != nil, done.grep != nil].filter { $0 }.count
        guard forms == 1, (done.grep == nil) == (done.inFile == nil) else { return .failure(JobRefusal(shapes)) }
        if done.command != nil, place == nil { return .failure(JobRefusal("A command check runs in where; pass where. Nothing was sent.")) }
        for path in [done.file, done.inFile].compactMap({ $0 }) where !path.hasPrefix("/") && !path.hasPrefix("~") && place == nil {
            return .failure(JobRefusal("\(path) is relative; pass where, or an absolute path. Nothing was sent."))
        }
        if let pattern = done.grep {
            do { _ = try NSRegularExpression(pattern: pattern) }
            catch { return .failure(JobRefusal("grep is not a regular expression: \(error.localizedDescription). Nothing was sent.")) }
        }
        return .success(done)
    }

}
