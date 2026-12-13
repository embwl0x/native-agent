import Foundation
import PersistenceCore
import MindCore
// Blueprint: | `FileBackedDreamDiary+PendingWork.swift` | Read settled dream completion from saved work journals |

extension FileBackedDreamDiary {
    public static func savedSettledCompletion(dataRoot: URL, since: Date, through: Date) throws -> CognitiveSleepDreamReading.Completion? {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: DreamPendingWork.directory(dataRoot), includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        var latest: CognitiveSleepDreamReading.Completion?
        var failures: [String] = []
        for file in files {
            do {
                let work = try JSONDecoder().decode(DreamPendingWork.self, from: Data(contentsOf: file))
                guard file.lastPathComponent == work.id.uuidString + ".json" else {
                    throw PersistenceCoreError.ioFailure("dream work identity differs from its path")
                }
                guard let completion = work.settledCompletion, completion.occurredAt >= since,
                      completion.occurredAt <= through else { continue }
                if latest.map({ $0.occurredAt < completion.occurredAt }) ?? true {
                    latest = .init(id: work.id, occurredAt: completion.occurredAt)
                }
            } catch {
                failures.append("\(file.path) completion unavailable: \(error)")
            }
        }
        if let latest { return latest }
        if !failures.isEmpty { throw PersistenceCoreError.ioFailure(failures.joined(separator: "; ")) }
        return nil
    }
}
