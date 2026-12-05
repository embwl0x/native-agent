import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `PersonaSystemActions.swift` | Descriptor-fenced persona, skill and workspace reads |

package enum PersonaSystemActions {


    static func personaRootURL(_ ctx: ConnectorActionContext) -> URL {
        ctx.personaRoot ?? PersistenceCore.defaultPersonaRoot(dataRoot: dataRootURL(ctx))
    }

    static func dataRootURL(_ ctx: ConnectorActionContext) -> URL {
        ctx.dataRoot ?? PersistenceCore.defaultDataRoot()
    }


    package static func personaRead(_ input: [String: JSONValue], _ ctx: ConnectorActionContext, selectedDocument: URL? = nil) -> JSONValue {
        let kind = SwiftNativePersonaEngine.canonicalizeKind((input["kind"]?.stringValue ?? ""))
        if selectedDocument == nil, !SwiftNativePersonaEngine.personaReadKinds.contains(kind) {
            let allowed = SwiftNativePersonaEngine.personaReadKinds.sorted().joined(separator: ", ")
            return FileSystemActions.errResult(
                "kind must be one of: \(allowed)", code: "bad_input")
        }
        let personaRoot = personaRootURL(ctx)
        guard let target = selectedDocument ?? SwiftNativePersonaEngine.personaDocumentPath(kind: kind, root: personaRoot) else {
            return FileSystemActions.errResult("Could not resolve persona path", code: "bad_input")
        }

        let resolved = NativeAgentWorkspaceRoot.canonicalFileURL(target)
        let rootPath = personaRoot.resolvingSymlinksInPath().path
        guard let tail = NativeAgentWorkspaceRoot.relativePath(resolved.path, under: rootPath), !tail.isEmpty else {
            return FileSystemActions.errResult("Persona path escapes personaRoot.", code: "path_not_allowed")
        }
        if FileSystemActions.isSensitiveDataPath(resolved, ctx) {
            return FileSystemActions.errResult(
                "Persona file resolves to a protected credential or policy path.", code: "path_not_allowed")
        }
        if !FileManager.default.fileExists(atPath: resolved.path) {
            return FileSystemActions.errResult(
                "Persona file not found: \(target.path)", code: "persona_not_found")
        }
        let content: String
        do {
            let handle = try FileSystemActions.openRegularReadHandle(resolved)
            defer { try? handle.close() }
            let bytes = try handle.readToEnd() ?? Data()
            guard let decoded = String(data: bytes, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            content = decoded
        } catch let error as FileSystemActions.FileReadFailure {
            return FileSystemActions.errResult(error.message, code: error.code)
        } catch {
            return FileSystemActions.errResult(
                String(describing: error), code: "persona_not_found")
        }
        let sizeBytes = content.utf8.count
        return .object([
            "ok": .bool(true),
            "kind": .string(kind),
            "status": .string("ok"),
            "path": .string(target.path),
            "content": .string(content),
            "size_bytes": .int(Int64(sizeBytes)),
        ])
    }


    static func personaListSkills(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        let verbose = boolField(input["verbose"])
        func pagingInteger(_ name: String) -> Int? {
            guard let value = input[name] else { return 0 }
            guard case .int(let number) = value else { return nil }
            return Int(exactly: number)
        }
        guard let limit = pagingInteger("limit"), let offset = pagingInteger("offset") else {
            return FileSystemActions.errResult("limit and offset must be representable integers, or omitted.", code: "bad_input")
        }

        let dataRoot = dataRootURL(ctx)
        var records: [String: DeskCore.SkillRecord] = [:]
        let entries: [DeskCore.SkillRecord]
        do {
            entries = try InstalledSkillInventory.entries(dataRoot: dataRoot)
        } catch {
            return FileSystemActions.errResult(
                "Could not load skill inventory: \(error.localizedDescription)", code: "skill_inventory_unavailable")
        }
        for entry in entries {
            records[entry.name] = entry
        }

        let sortedNames = records.keys.sorted()
        let totalCount = sortedNames.count

        var pageNames = sortedNames
        if offset != 0 {
            let count = pageNames.count
            let start: Int
            if offset >= 0 {
                start = Swift.min(offset, count)
            } else {
                start = Swift.max(count + offset, 0)
            }
            pageNames = start < count ? Array(pageNames[start...]) : []
        }
        if limit > 0 && limit < pageNames.count {
            pageNames = Array(pageNames[0..<limit])
        }

        let fullRecords = pageNames.compactMap { records[$0] }
        let manifest: [JSONValue]
        if verbose {
            manifest = fullRecords.map { skill in
                var row: [String: JSONValue] = ["name": .string(skill.name), "source": .string("persona"),
                    "path": .string(skill.bodyPath ?? ""), "description": .string(skill.description)]
                if !skill.triggers.isEmpty { row["triggers"] = .array(skill.triggers.map(JSONValue.string)) }
                if let kind = skill.kind { row["kind"] = .string(kind) }
                if let count = skill.useCount { row["use_count"] = .int(Int64(count)) }
                return .object(row)
            }
        } else {
            manifest = fullRecords.map {
                .object([
                    "name": .string($0.name),
                    "description": .string($0.description),
                    "source": .string("persona"),
                ])
            }
        }

        let sources: [String: JSONValue] = [
            "persona": .int(Int64(fullRecords.count)),
            "data": .int(0),
            "registry_only": .int(0),
        ]
        return .object([
            "ok": .bool(true),
            "skills": .array(pageNames.map { .string($0) }),
            "status": .string("ok"),
            "manifest": .array(manifest),
            "count": .int(Int64(totalCount)),
            "returned": .int(Int64(pageNames.count)),
            "sources": .object(sources),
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
            // Workspace may not exist yet on first run — empty, not an error.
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
            // Report paths relative to the resolved workspace root; do not resolve child symlinks away from listed names.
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

private func boolField(_ v: JSONValue?) -> Bool {
    switch v ?? .null {
    case .bool(let b): return b
    case .int(let i): return i != 0
    case .double(let d): return d != 0
    case .string(let s): return !s.isEmpty
    default: return false
    }
}

private func relativePath(of entry: URL, base: URL) -> String {
    NativeAgentWorkspaceRoot.relativePath(entry.path, under: base.path) ?? entry.lastPathComponent
}
