import Foundation
import PersistenceCore
// Blueprint: | `FileSenseRegistry+Sharing.swift` | Portable code/record export to the chosen destination |

extension FileSenseRegistry {
    struct Bundle: Encodable, Sendable {
        var format = 1
        var record: SenseRecord
        var codeFiles: [String: Data]
    }

    public func exportBundle(id: String, version reviewedVersion: Int, digest: String?, to destination: URL) async throws {
        try await withStore { store in
            let version = store.senses[try Self.index(id, in: store)].current
            guard version.record.version == reviewedVersion, version.record.candidateDigest == digest else {
                throw Self.failure("The reviewed sense version is no longer selected. Refresh the page before sharing.")
            }
            guard version.record.language != .native else { throw Self.failure("Built-in native code cannot be shared as a portable sense.") }
            if let failure = version.sourceFailure { throw Self.failure(failure) }
            guard let names = version.files else { throw Self.failure("Sense source membership has not been checked.") }
            let files = try self.sourceFiles(version.record).filter { names.contains($0.key) }
            var record = version.record
            record.reach.readPaths = []
            record.uses = 0
            record.corrections = 0
            record.lastUsedAt = nil
            record.enabledAt = nil
            record.grownBecause = nil
            record.unavailableReason = nil
            record.candidateDigest = nil
            record.disabledBy = nil
            let bytes = try Self.encode(Bundle(record: record, codeFiles: files))
            guard bytes.count <= Self.maximumBundleBytes else { throw Self.failure("Sense bundle exceeds the size limit.") }
            let target = destination.standardizedFileURL
            let resolved = target.resolvingSymlinksInPath()
            let dataRoot = self.root.deletingLastPathComponent()
            guard NativeAgentWorkspaceRoot.relativePath(resolved.path, under: dataRoot.path) == nil else {
                throw Self.failure("Export destination must be outside the private data root.")
            }
            guard !FileManager.default.fileExists(atPath: target.path) else { throw Self.failure("Export destination already exists.") }
            _ = try Self.safeURL(target.lastPathComponent, under: target.deletingLastPathComponent())
            let stage = target.deletingLastPathComponent().appendingPathComponent(".sense-export-\(UUID().uuidString)")
            do {
                try bytes.write(to: stage, options: .withoutOverwriting)
                try FileManager.default.linkItem(at: stage, to: target)
                try FileManager.default.removeItem(at: stage)
            } catch {
                if FileManager.default.fileExists(atPath: stage.path) {
                    do { try FileManager.default.removeItem(at: stage) }
                    catch { Self.report(error) }
                }
                throw error
            }
            return (false, ())
        }
    }
}
