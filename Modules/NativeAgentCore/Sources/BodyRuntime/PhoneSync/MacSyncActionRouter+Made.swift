import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MacSyncActionRouter+Made.swift` | One checked copy of the Make version the phone opens, served in ranges while the source and its rendition stand |

extension MacSyncActionRouter {
    struct MadeDownload {
        let ref: String
        let version: Int
        let snapshot: Task<MadeSnapshot, any Error>
        var served: Set<Int> = []
    }

    struct MadeSnapshot: Sendable {
        let source: URL
        let original: SnapshotTailOpLog.FileStamp
        let file: URL
        let stamp: SnapshotTailOpLog.FileStamp
        let name: String
        let revision: String
        let contents: Data
    }

    func madeFileResponse(_ action: InboxAction) async throws -> [String: String] {
        guard let raw = action.payload["request"] else {
            throw PartCallError(code: "made_file_request", message: "Say which file to open.")
        }
        let request = try JSONDecoder().decode(MadeFileRequest.self, from: Data(raw.utf8))
        let part: MadeFilePart
        do {
            part = try await madePart(request)
        } catch is KeptCopy.Changed {
            throw PartCallError(code: "made_file_changed", message: "This file is missing or changed on the Mac. Open it again.")
        }
        return ["status": "ok", "ok": "true", "file": String(decoding: try JSONEncoder().encode(part), as: UTF8.self)]
    }

    private func madePart(_ request: MadeFileRequest) async throws -> MadeFilePart {
        let studio = MakeStudio(dataRoot: sync.dataRoot)
        let engine = sync.engine
        let generation = engine.snapshotLifecycleGeneration
        var active = engine.madeDownload?.snapshot
        do {
            let (meta, version, source) = try await Self.piece(request, studio: studio)
            guard generation == engine.snapshotLifecycleGeneration else { throw CancellationError() }
            let task: Task<MadeSnapshot, any Error>
            if let held = engine.madeDownload, held.ref == request.ref, held.version == version.n, request.revision != nil {
                task = held.snapshot
            } else {
                task = Task { try await Self.snapshot(source, meta, studio: studio) }
                engine.madeDownload = MadeDownload(ref: request.ref, version: version.n, snapshot: task)
            }
            active = task
            let snapshot = try await task.value
            let part = try await Self.read(snapshot, request, source: source, version: version.n)
            if engine.madeDownload?.snapshot == task {
                engine.madeDownload?.served.insert(part.part)
                if engine.madeDownload?.served.count == part.parts { engine.madeDownload = nil }
            }
            return part
        } catch {
            if engine.madeDownload?.snapshot == active { engine.madeDownload = nil }
            throw error
        }
    }

    @concurrent private nonisolated static func piece(_ request: MadeFileRequest, studio: MakeStudio) async throws
        -> (MakeStudio.Meta, MakeStudio.Version, URL) {
        guard let meta = try studio.readMeta(request.ref),
              let wanted = request.version.map(meta.made) ?? meta.versions.last else {
            throw PartCallError(code: "made_file_missing", message: "This isn't in Make any more.")
        }
        return (meta, wanted, try await studio.leaving(meta, wanted))
    }

    @concurrent private nonisolated static func snapshot(_ source: URL, _ meta: MakeStudio.Meta, studio: MakeStudio) async throws -> MadeSnapshot {
        guard let original = SnapshotTailOpLog.fileStamp(source), original != .absent else { throw KeptCopy.Changed() }
        let file: URL
        if case .present(_, _, let size, _, _, _, _) = original, size > MadeFilePart.sizeLimit,
           let smaller = try await KeptCopy.fitting(source, within: MadeFilePart.sizeLimit) {
            file = smaller
        } else { file = source }
        guard let stamp = SnapshotTailOpLog.fileStamp(file), stamp != .absent else { throw KeptCopy.Changed() }
        let facts = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
        guard facts.isRegularFile == true, let size = facts.fileSize, let changed = facts.contentModificationDate else {
            throw PartCallError(code: "made_file_missing", message: "That file is no longer on the Mac.")
        }
        guard size <= MadeFilePart.sizeLimit else {
            throw PartCallError(code: "made_file_large", message:
                "This is \(size.formatted(.byteCount(style: .file))), too big to bring to the phone. Open it on the Mac.")
        }
        let contents = try KeptCopy.verified(file).bytes
        guard contents.count == size else { throw KeptCopy.Changed() }
        return MadeSnapshot(source: source, original: original, file: file, stamp: stamp,
                            name: studio.name(meta) + (file == source ? "" : " (smaller copy)"),
                            revision: InHand.Rendition.revision(size: size, changed: changed), contents: contents)
    }

    @concurrent private nonisolated static func read(_ snapshot: MadeSnapshot, _ request: MadeFileRequest,
                                                      source: URL, version: Int) async throws -> MadeFilePart {
        guard request.revision == nil || request.revision == snapshot.revision else {
            throw PartCallError(code: "made_file_changed", message: "This changed while it was coming over. Open it again.")
        }
        guard source == snapshot.source, SnapshotTailOpLog.fileStamp(source) == snapshot.original,
              source == snapshot.file || SnapshotTailOpLog.fileStamp(snapshot.file) == snapshot.stamp else { throw KeptCopy.Changed() }
        let size = snapshot.contents.count, part = request.part
        let parts = max(1, (size + MadeFilePart.partBytes - 1) / MadeFilePart.partBytes)
        guard (0..<parts).contains(part) else {
            throw PartCallError(code: "made_file_part", message: "This file has no such part.")
        }
        let start = part * MadeFilePart.partBytes
        let bytes = snapshot.contents.subdata(in: start..<min(start + MadeFilePart.partBytes, size))
        return MadeFilePart(name: snapshot.name, type: MakeStudio.fileType(snapshot.file), version: version,
                            revision: snapshot.revision, size: size, part: part, parts: parts, bytes: bytes)
    }
}
