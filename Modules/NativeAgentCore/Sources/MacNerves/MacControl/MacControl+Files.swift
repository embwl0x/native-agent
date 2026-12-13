import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacControl+Files.swift` | Fenced Mac file reads, writes, listing, moves and trash |

extension MacControl {
    @concurrent nonisolated func handleFileRead(_ body: [String: JSONValue]) async throws -> MacControlResult {
        guard let path = body["path"]?.stringValue, !path.isEmpty else {
            throw MacControlError.missingField("path")
        }
        try Self.denySensitivePath(MacControlSensitivePathFence.reason(forPath: path))
        let maxBytes = max(1, min(body["max_bytes"]?.integerValue.flatMap(Int.init(exactly:)) ?? 1_000_000, 1_000_000))
        let started = now()
        let url = NativeAgentWorkspaceRoot.canonicalFileURL(NativeAgentWorkspaceRoot.fileCandidate(
            path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)))
        try Self.denySensitivePath(MacControlSensitivePathFence.reason(forPath: url.path))
        let rawData: Data
        do {
            rawData = try fileManagerAdapter.readData(at: url, maxBytes: MacFileText.sampleLimit(for: maxBytes) + 1)
        } catch {
            throw MacControlError.ioFailure("read \(path): \(error)")
        }
        guard let window = MacFileText.window(rawData, maxBytes: maxBytes) else {
            let failure = MacDocumentRead.ExtractionFailure.unreadableTextEncoding
            return MacControlResult(ok: false, action: "file/read", output: .object([
                "path": .string(path),
                "bytes": .int(Int64(rawData.count)),
                "message": .string("""
                    The encoding of the bytes read from \(path) could not be determined and decoded losslessly. No text was returned; inspect the file's \
                    encoding or damaged bytes.
                    """),
            ]), error: failure.rawValue, durationMs: Int(now().timeIntervalSince(started) * 1000))
        }
        let sha256Hex: String
        sha256Hex = SHA256Hex.of(window.data)
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        return MacControlResult(
            ok: true,
            action: "file/read",
            output: .object([
                "path": .string(path),
                "content": .string(window.content),
                "bytes": .int(Int64(window.data.count)),
                "encoding": .string(window.encoding),
                "encoding_source": .string(window.encodingSource),
                "truncated": .bool(window.truncated),
                "sha256": .string(sha256Hex),
            ]),
            error: nil,
            durationMs: durationMs
        )
    }


    @concurrent nonisolated func handleFileWrite(_ body: [String: JSONValue], phoneAppend: Bool?) async throws -> MacControlResult {
        guard let path = body["path"]?.stringValue, !path.isEmpty else {
            throw MacControlError.missingField("path")
        }
        try Self.denySensitivePath(MacControlSensitivePathFence.reason(forPath: path))
        try Self.denySensitivePath(MacControlSensitivePathFence.protectedSystemMutationReason(forPath: path))
        guard case .string(let content)? = body["content"] else {
            throw MacControlError.missingField("content")
        }
        let started = now()
        let url = NativeAgentWorkspaceRoot.canonicalFileURL(NativeAgentWorkspaceRoot.fileCandidate(
            path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)))
        try Self.denySensitivePath(MacControlSensitivePathFence.reason(forPath: url.path))
        try Self.denySensitivePath(MacControlSensitivePathFence.protectedSystemMutationReason(forPath: url.path))
        let appendValue = phoneAppend.map(JSONValue.bool) ?? body["append"]
        guard let append = FileSystemActions.writeAppend(appendValue) else {
            return MacControlResult(ok: false, action: "file/write",
                output: .object(["code": .string("bad_input"), "effects": .string("none")]),
                error: FileSystemActions.invalidWriteAppend, durationMs: Int(now().timeIntervalSince(started) * 1000),
                httpStatus: 400, verification: .notRequired)
        }
        let expected = Data(content.utf8)
        do {
            if phoneAppend == true {
                try fileManagerAdapter.appendByReplacing(expected, at: url)
            } else {
                try fileManagerAdapter.writeData(expected, to: url, append: append)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MacControlError.ioFailure("write \(path): \(error)")
        }
        let readback = fileReadback(
            fileManagerAdapter.readbackData(at: url, maxBytes: expected.count + (append ? 0 : 1), fromEnd: append),
            at: url, matches: { $0 == expected })
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        return MacControlResult(
            ok: true,
            action: "file/write",
            output: .object([
                "path": .string(path),
                "bytes": .int(Int64(content.utf8.count)),
                "append": .bool(append),
                "effects": .string("occurred"),
                "verified": readback.verified.map(JSONValue.bool) ?? .null,
                "readback": readback.detail,
            ]),
            error: nil,
            durationMs: durationMs,
            verification: readback.verified == true ? .satisfied : .unverified
        )
    }


    @concurrent nonisolated func handleFileList(_ body: [String: JSONValue]) async throws -> MacControlResult {
        guard let path = body["path"]?.stringValue, !path.isEmpty else {
            throw MacControlError.missingField("path")
        }
        try Self.denySensitivePath(MacControlSensitivePathFence.reason(forPath: path))
        let started = now()
        let url = NativeAgentWorkspaceRoot.canonicalFileURL(NativeAgentWorkspaceRoot.fileCandidate(
            path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)))
        try Self.denySensitivePath(MacControlSensitivePathFence.reason(forPath: url.path))
        let entries: [URL]
        do {
            entries = try fileManagerAdapter.listDirectory(at: url)
        } catch {
            throw MacControlError.ioFailure("list \(path): \(error)")
        }
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        let names = entries.map { JSONValue.string($0.lastPathComponent) }
        return MacControlResult(
            ok: true,
            action: "file/list",
            output: .object([
                "path": .string(path),
                "entries": .array(names),
                "count": .int(Int64(names.count)),
            ]),
            error: nil,
            durationMs: durationMs
        )
    }


    @concurrent nonisolated func handleFileMove(_ body: [String: JSONValue]) async throws -> MacControlResult {
        guard let src = body["src"]?.stringValue, !src.isEmpty else {
            throw MacControlError.missingField("src")
        }
        guard let dst = body["dst"]?.stringValue, !dst.isEmpty else {
            throw MacControlError.missingField("dst")
        }
        try Self.denySensitivePath(MacControlSensitivePathFence.mutationReason(forPath: src))
        try Self.denySensitivePath(MacControlSensitivePathFence.mutationReason(forPath: dst))
        try Self.denySensitivePath(MacControlSensitivePathFence.protectedSystemMutationReason(forPath: src))
        try Self.denySensitivePath(MacControlSensitivePathFence.protectedSystemMutationReason(forPath: dst))
        let started = now()
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let srcURL = NativeAgentWorkspaceRoot.canonicalFileURL(NativeAgentWorkspaceRoot.fileCandidate(src, relativeTo: base), followFinalLink: false)
        let dstURL = NativeAgentWorkspaceRoot.canonicalFileURL(NativeAgentWorkspaceRoot.fileCandidate(dst, relativeTo: base), followFinalLink: false)
        let resolvedSrc = NativeAgentWorkspaceRoot.canonicalFileURL(srcURL)
        let resolvedDst = NativeAgentWorkspaceRoot.canonicalFileURL(dstURL)
        try Self.denySensitivePath(MacControlSensitivePathFence.mutationReason(forPath: resolvedSrc.path))
        try Self.denySensitivePath(MacControlSensitivePathFence.mutationReason(forPath: resolvedDst.path))
        try Self.denySensitivePath(MacControlSensitivePathFence.protectedSystemMutationReason(forPath: resolvedSrc.path))
        try Self.denySensitivePath(MacControlSensitivePathFence.protectedSystemMutationReason(forPath: resolvedDst.path))
        do {
            try fileManagerAdapter.moveItem(from: srcURL, to: dstURL)
        } catch {
            throw MacControlError.ioFailure("move \(src) -> \(dst): \(error)")
        }
        let source = fileReadback(fileManagerAdapter.entry(at: srcURL), at: srcURL,
                                  absentMatches: true, matches: { _ in false })
        let destination = fileReadback(fileManagerAdapter.entry(at: dstURL), at: dstURL, matches: { _ in true })
        let verified = source.verified.flatMap { source in destination.verified.map { source && $0 } }
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        return MacControlResult(
            ok: true,
            action: "file/move",
            output: .object([
                "src": .string(src),
                "dst": .string(dst),
                "effects": .string("occurred"),
                "verified": verified.map(JSONValue.bool) ?? .null,
                "readback": .object(["src": source.detail, "dst": destination.detail]),
            ]),
            error: nil,
            durationMs: durationMs,
            verification: verified == true ? .satisfied : .unverified
        )
    }


    @concurrent nonisolated func handleFileTrash(_ body: [String: JSONValue]) async throws -> MacControlResult {
        guard let path = body["path"]?.stringValue, !path.isEmpty else {
            throw MacControlError.missingField("path")
        }
        try Self.denySensitivePath(MacControlSensitivePathFence.mutationReason(forPath: path))
        try Self.denySensitivePath(MacControlSensitivePathFence.protectedSystemMutationReason(forPath: path))
        let started = now()
        let url = NativeAgentWorkspaceRoot.canonicalFileURL(NativeAgentWorkspaceRoot.fileCandidate(
            path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)), followFinalLink: false)
        let resolved = NativeAgentWorkspaceRoot.canonicalFileURL(url)
        try Self.denySensitivePath(MacControlSensitivePathFence.mutationReason(forPath: resolved.path))
        try Self.denySensitivePath(MacControlSensitivePathFence.protectedSystemMutationReason(forPath: resolved.path))
        do {
            try fileManagerAdapter.trashItem(at: url)
        } catch {
            throw MacControlError.ioFailure("trash \(path): \(error)")
        }
        let readback = fileReadback(fileManagerAdapter.entry(at: url), at: url,
                                    absentMatches: true, matches: { _ in false })
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        return MacControlResult(
            ok: true,
            action: "file/trash",
            output: .object([
                "path": .string(path),
                "effects": .string("occurred"),
                "verified": readback.verified.map(JSONValue.bool) ?? .null,
                "readback": readback.detail,
            ]),
            error: nil,
            durationMs: durationMs,
            verification: readback.verified == true ? .satisfied : .unverified
        )
    }

    private nonisolated static func denySensitivePath(_ reason: String?) throws {
        if let reason { throw MacControlError.sensitivePathDenied(reason) }
    }

    private nonisolated func fileReadback<Value: Sendable>(
        _ read: FileBytes.CheckedRead<Value>, at url: URL,
        absentMatches: Bool = false, matches: (Value) -> Bool
    ) -> (verified: Bool?, detail: JSONValue) {
        switch read {
        case .present(let value):
            let verified = matches(value)
            return (verified, .object(["path": .string(url.path),
                                       "state": .string(verified ? "matched" : "mismatched")]))
        case .absent:
            return (absentMatches, .object(["path": .string(url.path), "state": .string("absent")]))
        case .unavailable(let error):
            let cause = error as NSError
            return (nil, .object(["path": .string(url.path), "state": .string("unavailable"),
                                  "error": .object(["domain": .string(cause.domain),
                                                     "code": .int(Int64(cause.code)),
                                                     "message": .string(cause.localizedDescription)])]))
        }
    }
}
