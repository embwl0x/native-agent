import SenseCore
import Foundation
import CryptoKit
import NativeAgentCore
import PersistenceCore
import DeskCore
import Darwin
// Blueprint: | `FileSystemActions.swift` | Resolve connector paths, scope allowed roots, fence sensitive stores and shape shared results |
package enum FileSystemActions {
    static func resolvePath(_ raw: String, repoRoot: URL?, workspaceRoot: URL? = nil, followFinalLink: Bool = true) -> URL {
        return NativeAgentWorkspaceRoot.canonicalFileURL(
            NativeAgentWorkspaceRoot.fileCandidate(raw, relativeTo: repoRoot ?? URL(fileURLWithPath: "."), workspaceRoot: workspaceRoot),
            followFinalLink: followFinalLink)
    }
    static func allowedRoots(_ ctx: ConnectorActionContext, write: Bool = false) -> [URL] {
        let mode = (ctx.fileAccess["mode"]?.stringValue ?? "").lowercased()
        let sandbox = (ctx.fileAccess["sandbox"]?.stringValue ?? "").lowercased()
        if mode == "full" || sandbox == "danger-full-access" {
            return []
        }
        var roots: [URL] = []
        func add(_ raw: URL) {
            guard !raw.path.isEmpty else { return }
            let u = raw.standardizedFileURL.resolvingSymlinksInPath()
            if !roots.contains(u) { roots.append(u) }
        }
        if let root = ctx.repoRoot { add(root) }
        if case .array(let arr)? = ctx.fileAccess["writableRoots"] {
            for v in arr { if case .string(let s) = v, !s.isEmpty { add(URL(fileURLWithPath: s)) } }
        }
        if case .array(let arr)? = ctx.fileAccess["addDirs"] {
            for v in arr { if case .string(let s) = v, !s.isEmpty { add(URL(fileURLWithPath: s)) } }
        }
        for r in ctx.extraAllowedRoots { add(r) }
        if let dr = ctx.dataRoot {
            add(dr.appendingPathComponent("skills"))
            if let appDataWrite = ctx.appDataWrite, !write || appDataWrite { add(dr) }
        }
        return roots
    }
    static func isWithinRoots(_ path: URL, _ roots: [URL]) -> Bool {
        let target = NativeAgentWorkspaceRoot.canonicalFileURL(path).path
        return roots.contains {
            NativeAgentWorkspaceRoot.relativePath(target, under: NativeAgentWorkspaceRoot.canonicalFileURL($0).path) != nil
        }
    }
    static func isSensitiveDataPath(_ path: URL, _ ctx: ConnectorActionContext) -> Bool {
        let dataRoot = (ctx.dataRoot ?? PersistenceCore.defaultDataRoot()).standardizedFileURL.resolvingSymlinksInPath()
        let resolved = path.standardizedFileURL.resolvingSymlinksInPath()
        return sensitiveEntry(resolved.path, under: dataRoot.path.lowercased(), part: ctx.appDataWrite != nil)
    }
    static func sensitiveEntry(_ path: String, under drPath: String, part: Bool) -> Bool {
        let pPath = path.lowercased()
        guard pPath.utf8.starts(with: drPath.utf8) else { return false }
        guard let relative = NativeAgentWorkspaceRoot.relativePath(pPath, under: drPath)
            ?? DataRootLives.relativePath(pPath, inLivesBeside: drPath) else { return false }
        var parts = relative.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) }
        if parts.count > 3, parts[0] == "backups", parts[2] == "data" { parts.removeFirst(3) }
        var prefix = ""
        for segment in parts {
            if !prefix.isEmpty { prefix += "/" }
            prefix += segment
            if connectorSensitiveDataSubpaths.contains(prefix) || part && connectorPartPrivateDataSubpaths.contains(prefix) { return true }
        }
        guard parts.count >= 2 else { return parts.count == 1 && (pPath as NSString).pathExtension == "bin" }
        switch parts[0] {
        case "connectors": return ["auth.json", "credential.json", "credentials.json"].contains(parts[parts.count - 1])
        case "tools": return parts[1].hasPrefix(".manifest_signing_key")
        case "catalog": return parts[1].hasPrefix(".pack_signing_key")
        default: return false
        }
    }
    static func sensitiveReadRefusal(_ resolved: URL) -> String {
        "Path '\(resolved.path)' is under a sensitive data sub-tree (OAuth tokens, "
            + "pairing secrets, provider credentials, trust policy). "
            + "Use the app's own actions such as app agent.introspect or memory.recall instead."
    }
    static func safeInt(_ value: JSONValue?, default def: Int) -> Int? {
        switch value ?? .null {
        case .null: return def
        case .int(let i): return Int(i)
        case .double(let d): return Int(exactly: d.rounded(.towardZero))
        case .string(let s):
            if s.isEmpty { return def }
            if let i = Int(s) { return i }
            return nil
        default: return nil
        }
    }
    static func errResult(_ message: String, code: String? = nil, folder: String? = nil, path: URL? = nil, pathKind: String? = nil) -> JSONValue {
        var obj: [String: JSONValue] = ["ok": .bool(false), "error": .string(message)]
        if let code { obj["error_code"] = .string(code) }
        if let folder { obj["folder"] = .string(folder) }
        if let path {
            obj["path"] = .string(path.path)
            let kind = code == "file_not_found" ? "missing" : pathKind
            if let kind { obj["path_kind"] = .string(kind) }
            if kind == "missing" {
                obj.merge(VerifiedPath.missingReadEvidence(path)) { _, value in value }
            }
        }
        return .object(obj)
    }
}
func isNull(_ v: JSONValue) -> Bool { if case .null = v { return true }; return false }
func jsonToStr(_ v: JSONValue) throws -> String {
    switch v {
    case .string(let s): return s
    case .bool(let b): return b ? "True" : "False"
    case .int(let i): return String(i)
    case .double(let d): return String(d)
    case .null: return "None"
    default: return try v.serialize(pretty: false)
    }
}
func jsonRepr(_ v: JSONValue?) -> String {
    guard let v else { return "None" }
    switch v {
    case .null: return "None"
    case .string(let s): return "'\(s)'"
    case .bool(let b): return b ? "True" : "False"
    case .int(let i): return String(i)
    case .double(let d): return String(d)
    default:
        do { return try v.serialize(pretty: false) }
        catch { return "[JSON serialization unavailable: \(error.localizedDescription)]" }
    }
}
func rootsRepr(_ roots: [URL]) -> String {
    "[" + roots.map { "'\($0.path)'" }.joined(separator: ", ") + "]"
}
