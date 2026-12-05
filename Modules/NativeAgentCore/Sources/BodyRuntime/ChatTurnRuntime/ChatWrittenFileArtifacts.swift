import Darwin
import Foundation
import NativeAgentShared
import UniformTypeIdentifiers
import PersistenceCore
import NativeAgentCore
import MacNerves
import DeskCore
// Blueprint: | `ChatWrittenFileArtifacts.swift` | `ChatWrittenFileArtifacts`: whole-file receipt selection and canonical recovery references |

public enum ChatWrittenFileArtifacts {
    public struct File {
        public let name: String
        public let mime: String
        public let bytes: Data
        public let reference: JSONValue
    }

    public static func files(from dispatches: [TurnEngineResult.ToolDispatchRecord],
                             maximumBytes: Int = 10_000_000) -> [File] {
        dispatches.compactMap { dispatch in
            guard dispatch.ranCall.tool == "write_file" else { return nil }
            let input = dispatch.ranCall.input
            guard case .object(let receipt) = dispatch.result, receipt["ok"] == .bool(true),
                  receipt["append"] == .bool(false), case .string(let content)? = input["content"],
                  receipt["bytes_written"] == .int(Int64(content.utf8.count)),
                  case .string(let path)? = input["path"], content.utf8.count <= maximumBytes else { return nil }
            let name = URL(fileURLWithPath: path).lastPathComponent
            guard !name.isEmpty, name.utf8.count <= 255, name != ".", name != "..",
                  !name.contains("/"), !name.contains("\\"),
                  name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            let mime = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let bytes = Data(content.utf8)
            var reference: [String: JSONValue] = [
                "type": .string("file"), "name": .string(name), "mime": .string(mime),
                "byteSize": .int(Int64(bytes.count)),
                "sha256": .string(SHA256Hex.of(bytes)),
            ]
            // Use the writer's resolved path, never the input's relative alias.
            // A missing reference remains visible to recovery as incomplete.
            if case .string(let savedPath)? = receipt["path"], savedPath.hasPrefix("/") {
                reference["path"] = .string(savedPath)
            }
            return File(name: name, mime: mime, bytes: bytes, reference: .object(reference))
        }
    }

    static func fileChanges(in value: JSONValue, tool: String?) -> [(path: String?, directory: String?, action: String)] {
        guard let receipt = value.objectValue, receipt["status"] != .string("preview"),
              receipt["execution"] != .string("preview") else { return [] }
        if let members = receipt["receipts"]?.arrayValue { return members.flatMap { fileChanges(in: $0, tool: nil) } }
        if let calls = receipt["calls"]?.arrayValue {
            return calls.compactMap { call in
                guard let row = CallLedger.published(call).objectValue, row["status"] == .string("ok"),
                      row["read_only"] == .bool(false), row["execution"] != .string("preview") else { return nil }
                return fileChange(row, at: row["artifacts"]?.objectValue?["at"]?.objectValue ?? [:], tool: row["call"]?.stringValue)
            }
        }
        let reply = ToolResult(value)
        guard reply.outcome == .succeeded, !reply.isOpen,
              receipt["ok"] == .bool(true) || reply.status != nil || receipt["execution"] == .string("executed") else { return [] }
        guard receipt["read_only"] != .bool(true), reply.effects != ToolFailureError.Effects.none else { return [] }
        let body = receipt["result"]?.objectValue ?? receipt
        let action = receipt["action"]?.stringValue ?? tool
        return fileChange(body, at: body, tool: action).map { [$0] } ?? []
    }

    private static func fileChange(_ receipt: [String: JSONValue], at location: [String: JSONValue], tool: String?)
        -> (path: String?, directory: String?, action: String)? {
        let action = tool.flatMap { ToolNameAliases.foldedTools[$0] } ?? tool ?? "file write"
        guard receipt["effects"] != .string("none"), receipt["effects"] != .string("unknown"),
              receipt["changed"] != .bool(false), receipt["status"] != .string("no_change"),
              ["files.write", "files.copy", "files.move", "files.trash", "files.patch", "mail.save_attachment", "mac.screenshot_save"].contains(action)
                || receipt["bytes_written"]?.exactIntegerValue != nil else { return nil }
        let path = (location["destination"] ?? location["path"])?.nonblankString
        return (path, location["cwd"]?.nonblankString, action)
    }

    /// Capture files changed since turn acceptance beside landed writes, including renders produced by other apps.
    /// Admit only policy-reachable, resolved folders outside the data root; ignore hidden files and report unreadable or oversized folders.
    public static func world(from dispatches: [TurnEngineResult.ToolDispatchRecord], since: Date, dataRoot: URL, turn: Turn) async -> JSONValue? {
        var folders: [String] = [], notes: [JSONValue] = []
        func landed(_ folder: String) { if !folders.contains(folder) { folders.append(folder) } }
        func note(_ path: String, _ words: String) { notes.append(.object(["path": .string(path), "note": .string(words)])) }
        for dispatch in dispatches where dispatch.ranCall.input["preview"] != .bool(true) {
            for change in fileChanges(in: dispatch.result, tool: dispatch.ranCall.tool) {
                if let path = change.path {
                    note(path, change.action)
                    if path.hasPrefix("/") { landed(URL(fileURLWithPath: path).deletingLastPathComponent().path) }
                } else if let cwd = change.directory, cwd.hasPrefix("/") {
                    landed(cwd)
                } else {
                    note(change.action, "writes not listed")
                }
            }
        }
        let policy = SwiftToolDispatcher(dataRoot: dataRoot, allowProcessGlobalTools: false)
        let own = dataRoot.standardizedFileURL.resolvingSymlinksInPath().path
        var changed: [(Date, JSONValue)] = []
        // One shared budget charges folder opens, raw entries and metadata reads; report every unreached portion.
        var budget = captureBudget
        for written in folders {
            guard budget > 0 else { note(written, "not listed: this turn's listing ran out of budget"); continue }
            guard let folder = try? await policy.resolveTrustedFilePath(turn: turn, written),
                  NativeAgentWorkspaceRoot.relativePath(folder.path, under: own) == nil else { continue }
            budget -= 1
            // The folder admitted, listed through its verified descriptor: no
            // component, and no entry, is followed if it became a link.
            let descriptor: Int32
            do { descriptor = try VerifiedPath.open(folder, flags: O_RDONLY | O_DIRECTORY) }
            catch let failure as VerifiedPath.Failure { note(folder.path, "unavailable: " + failure.message); continue }
            catch { note(folder.path, "unavailable: " + error.localizedDescription); continue }
            guard let directory = fdopendir(descriptor) else {
                note(folder.path, "unavailable: " + (unsafe String(cString: strerror(errno))))
                close(descriptor)
                continue
            }
            defer { unsafe closedir(directory) }
            errno = 0
            while let pointer = unsafe readdir(directory) {
                budget -= 1
                guard budget > 0 else { note(folder.path, "partly listed: this turn's listing ran out of budget"); break }
                var raw = unsafe pointer.pointee.d_name
                let name = withUnsafePointer(to: &raw) {
                    unsafe $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { unsafe String(cString: $0) }
                }
                guard !name.hasPrefix(".") else { continue }
                budget -= 1
                let path = folder.appendingPathComponent(name).path
                var metadata = stat()
                guard unsafe fstatat(dirfd(directory), name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                    note(path, "unavailable: " + (unsafe String(cString: strerror(errno))))
                    errno = 0
                    continue
                }
                let modified = Date(timeIntervalSince1970: Double(metadata.st_mtimespec.tv_sec) + Double(metadata.st_mtimespec.tv_nsec) / 1e9)
                guard modified >= since else { continue }
                var entry: [String: JSONValue] = ["path": .string(path), "modified": .string(ISO8601DateFormatter().string(from: modified))]
                if metadata.st_mode & S_IFMT == S_IFDIR { entry["folder"] = .bool(true) }
                else if metadata.st_mode & S_IFMT == S_IFREG { entry["bytes"] = .int(Int64(metadata.st_size)) }
                changed.append((modified, .object(entry)))
            }
            if errno != 0, budget > 0 { note(folder.path, "unavailable: " + (unsafe String(cString: strerror(errno)))) }
        }
        let all = changed.sorted { $0.0 > $1.0 }.prefix(16).map(\.1) + notes
        return all.isEmpty ? nil : .array(all)
    }

    static let captureBudget = 2000
}
