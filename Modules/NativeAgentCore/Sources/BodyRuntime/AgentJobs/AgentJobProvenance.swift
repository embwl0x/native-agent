import Foundation
import SenseCore
// Blueprint: | `AgentJobProvenance.swift` | Job artifact provenance, its registration contract, and the make a job already registered from the same bytes. |

public struct AgentJobProvenance: Sendable {
    public let contact: String
    public let peerID: String?
    public let job: String
    public let brief: String
    let since: Date
    var held: Set<String>
    public var madeBy: String { "made by \(contact) for \(job)" }

    func registered(_ file: URL, in studio: MakeStudio) throws -> (ref: String, version: Int)? {
        let folders: [URL]
        do { folders = try FileManager.default.contentsOfDirectory(at: studio.root, includingPropertiesForKeys: [.contentModificationDateKey]) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        for folder in folders where MakeStudio.isRef(folder.lastPathComponent) && !held.contains(folder.lastPathComponent) {
            guard let changed = try folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, changed >= since,
                  let meta = try? studio.readMeta(folder.lastPathComponent),
                  let version = meta.versions.last(where: { $0.jobID == job && $0.filename == file.lastPathComponent }),
                  FileManager.default.contentsEqual(atPath: file.path, andPath: studio.url(meta.ref, version).path) else { continue }
            return (meta.ref, version.n)
        }
        return nil
    }
}

public typealias AgentJobRegistrar = @Sendable (_ file: URL, _ provenance: AgentJobProvenance) async throws -> (ref: String, version: Int)
