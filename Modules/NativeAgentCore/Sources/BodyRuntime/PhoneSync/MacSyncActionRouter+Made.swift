import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `MacSyncActionRouter+Made.swift` | The real file behind one version of a Make piece the phone opened, handed over one part at a time, a film of places as the one video they make, a smaller copy of one too big to bring; a file that changed between parts is said, never mixed |

extension MacSyncActionRouter {
    private struct MadeSource: Sendable {
        let file: URL
        let name: String
        let version: Int
    }

    func madeFileResponse(_ action: InboxAction) async throws -> [String: String] {
        guard let raw = action.payload["request"] else {
            throw PartCallError(code: "made_file_request", message: "Say which file to open.")
        }
        let request = try JSONDecoder().decode(MadeFileRequest.self, from: Data(raw.utf8))
        let source = try await Self.pieceSource(ref: request.ref, version: request.version, studio: MakeStudio(dataRoot: sync.dataRoot))
        let part = try await Self.read(source, part: request.part, revision: request.revision)
        return ["status": "ok", "ok": "true", "file": String(decoding: try JSONEncoder().encode(part), as: UTF8.self)]
    }

    @concurrent private nonisolated static func pieceSource(ref: String, version: Int?, studio: MakeStudio) async throws -> MadeSource {
        guard let meta = try studio.readMeta(ref),
              let wanted = version.map(meta.made) ?? meta.versions.last else {
            throw PartCallError(code: "made_file_missing", message: "This isn't in Make any more.")
        }
        let file = try await studio.leaving(meta, wanted), name = studio.name(meta)
        guard let going = await KeptCopy.fitting(file, within: MadeFilePart.sizeLimit), going != file else { return MadeSource(file: file, name: name, version: wanted.n) }
        return MadeSource(file: going, name: name + " (smaller copy)", version: wanted.n)
    }

    @concurrent private nonisolated static func read(_ source: MadeSource, part: Int, revision: String?) async throws -> MadeFilePart {
        let facts: URLResourceValues
        do { facts = try source.file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]) }
        catch { throw PartCallError(code: "made_file_missing", message: "That file is no longer on the Mac.") }
        guard facts.isRegularFile == true, let size = facts.fileSize, let changed = facts.contentModificationDate else {
            throw PartCallError(code: "made_file_missing", message: "That file is no longer on the Mac.")
        }
        guard size <= MadeFilePart.sizeLimit else {
            throw PartCallError(code: "made_file_large", message:
                "This is \(size.formatted(.byteCount(style: .file))), too big to bring to the phone. Open it on the Mac.")
        }
        let current = InHand.Rendition.revision(size: size, changed: changed)
        guard revision == nil || revision == current else {
            throw PartCallError(code: "made_file_changed", message: "This changed while it was coming over. Open it again.")
        }
        let parts = max(1, (size + MadeFilePart.partBytes - 1) / MadeFilePart.partBytes)
        guard (0..<parts).contains(part) else {
            throw PartCallError(code: "made_file_part", message: "This file has no such part.")
        }
        let handle = try FileHandle(forReadingFrom: source.file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(part * MadeFilePart.partBytes))
        let bytes = try handle.read(upToCount: MadeFilePart.partBytes) ?? Data()
        guard bytes.count == min(MadeFilePart.partBytes, size - part * MadeFilePart.partBytes) else {
            throw PartCallError(code: "made_file_changed", message: "This changed while it was coming over. Open it again.")
        }
        return MadeFilePart(name: source.name, type: MakeStudio.fileType(source.file), version: source.version,
                            revision: current, size: size, part: part, parts: parts, bytes: bytes)
    }
}
