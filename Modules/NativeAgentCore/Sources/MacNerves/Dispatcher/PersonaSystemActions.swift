import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `PersonaSystemActions.swift` | Workspace reads; the persona read's result |

package enum PersonaSystemActions {


    static func dataRootURL(_ ctx: ConnectorActionContext) -> URL {
        ctx.dataRoot ?? PersistenceCore.defaultDataRoot()
    }

    package static func personaUnreadable(_ error: any Error) -> JSONValue {
        FileSystemActions.errResult("Could not read the self from mind: \(error.localizedDescription)", code: "persona_unreadable")
    }

    package static func personaReadResult(kind: String, document: String, content: String?) -> JSONValue {
        guard let content else {
            return FileSystemActions.errResult("\(document) is not held in mind.", code: "persona_not_found")
        }
        return .object([
            "ok": .bool(true),
            "kind": .string(kind),
            "status": .string("ok"),
            "content": .string(content),
            "size_bytes": .int(Int64(content.utf8.count)),
            "content_digest": .string(SHA256Hex.of(Data(content.utf8))),
        ])
    }


    static func workspaceList(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        let workspaceRoot = workspaceRootURL(ctx)
        var subdir = (input["subdir"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while subdir.hasPrefix("/") { subdir.removeFirst() }

        let resolvedRoot = workspaceRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rawTarget = subdir.isEmpty
            ? resolvedRoot
            : resolvedRoot.appendingPathComponent(subdir)
        let resolvedTarget = rawTarget.standardizedFileURL.resolvingSymlinksInPath()

        if NativeAgentWorkspaceRoot.relativePath(resolvedTarget.path, under: resolvedRoot.path) == nil {
            return FileSystemActions.errResult(
                "subdir '\(subdir)' escapes workspace root '\(workspaceRoot.path)'",
                code: "path_not_allowed")
        }

        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: resolvedTarget.path, isDirectory: &isDir)
        if !exists {
            return .object([
                "ok": .bool(true),
                "root": .string(workspaceRoot.path),
                "status": .string("ok"),
                "items": .array([]),
                "count": .int(0),
            ])
        }

        let fm = FileManager.default
        let children: [URL]
        do {
            children = try fm.contentsOfDirectory(
                at: resolvedTarget,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                options: [])
        } catch {
            return .object([
                "ok": .bool(false),
                "error": .string(String(describing: error)),
            ])
        }

        struct Entry { let isDir: Bool; let name: String; let size: Int64 }
        var entries: [Entry] = []
        for child in children {
            let name = child.lastPathComponent
            if name == ".gitkeep" { continue }
            let attrs: [FileAttributeKey: Any]
            do { attrs = try fm.attributesOfItem(atPath: child.path) }
            catch { return .object(["ok": .bool(false), "status": .string("unavailable"),
                "error": .string("Metadata for \(child.path) could not be read: \(error.localizedDescription)")]) }
            guard let type = attrs[.type] as? FileAttributeType,
                  let bytes = attrs[.size] as? NSNumber else {
                return .object(["ok": .bool(false), "status": .string("unavailable"),
                    "error": .string("Metadata for \(child.path) has no file type or size. Read the folder again.")])
            }
            let isDirectory = type == .typeDirectory
            let size: Int64 = isDirectory ? 0 : bytes.int64Value
            entries.append(Entry(isDir: isDirectory, name: name, size: size))
        }
        entries.sort { a, b in
            let aFile = a.isDir ? 0 : 1
            let bFile = b.isDir ? 0 : 1
            if aFile != bFile { return aFile < bFile }
            return a.name < b.name
        }

        var items: [JSONValue] = []
        for e in entries {
            let entryPath = resolvedTarget.appendingPathComponent(e.name)
            let rel = relativePath(of: entryPath, base: resolvedRoot)
            items.append(.object([
                "path": .string(rel),
                "size_bytes": .int(e.size),
                "is_dir": .bool(e.isDir),
            ]))
        }
        return .object([
            "ok": .bool(true),
            "root": .string(workspaceRoot.path),
            "status": .string("ok"),
            "items": .array(items),
            "count": .int(Int64(items.count)),
        ])
    }

    static func workspaceRootURL(_ ctx: ConnectorActionContext) -> URL {
        ctx.workspaceRoot ?? NativeAgentWorkspaceRoot.resolve(dataRoot: dataRootURL(ctx))
    }


    static func timeNow(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        ClockReply.read(input) { $0.local }
    }
}

private func relativePath(of entry: URL, base: URL) -> String {
    NativeAgentWorkspaceRoot.relativePath(entry.path, under: base.path) ?? entry.lastPathComponent
}
