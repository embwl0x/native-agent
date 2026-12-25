import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `PersonaSystemActions.swift` | Workspace reads |

package enum PersonaSystemActions {


    static func dataRootURL(_ ctx: ConnectorActionContext) -> URL {
        ctx.dataRoot ?? PersistenceCore.defaultDataRoot()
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

        let fm = FileManager.default
        let children: [URL]
        do {
            children = try fm.contentsOfDirectory(
                at: resolvedTarget,
                includingPropertiesForKeys: [],
                options: [])
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            children = []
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
            if a.isDir != b.isDir { return a.isDir }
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
