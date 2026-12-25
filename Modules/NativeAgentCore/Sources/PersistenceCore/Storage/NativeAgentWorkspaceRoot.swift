import Foundation
// Blueprint: | `NativeAgentWorkspaceRoot.swift` | Byte-exact containment and entry identity; callers own admission. |

public enum NativeAgentWorkspaceRoot {
    public static func relativePath(_ path: String, under root: String) -> String? {
        if path.utf8.elementsEqual(root.utf8) { return "" }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.utf8.starts(with: prefix.utf8) else { return nil }
        return String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
    }

    public static func resolve(
        dataRoot: URL = defaultDataRoot(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        if let raw = environment["NATIVE_AGENT_WORKSPACE_ROOT"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath)
                .standardizedFileURL
        }

        if let repoRoot = resolveSandboxRepoRoot(dataRoot: dataRoot, fileManager: fileManager) {
            return repoRoot
                .appendingPathComponent("workspace", isDirectory: true)
                .standardizedFileURL
        }

        return dataRoot
            .appendingPathComponent("workspace", isDirectory: true)
            .standardizedFileURL
    }

    public static func resolveFileMutationPath(_ raw: String, dataRoot: URL) -> URL {
        let workspace = resolve(dataRoot: dataRoot)
        return canonicalFileURL(fileCandidate(raw, relativeTo: workspace, workspaceRoot: workspace))
    }

    public static func resolveFileEntryPath(_ raw: String, dataRoot: URL) -> URL {
        let workspace = resolve(dataRoot: dataRoot)
        return canonicalFileURL(fileCandidate(raw, relativeTo: workspace, workspaceRoot: workspace), followFinalLink: false)
    }

    public static func canonicalFileURL(_ candidate: URL, followFinalLink: Bool = true) -> URL {
        let entry = candidate.standardizedFileURL
        let resolved = followFinalLink || entry.path == "/" ? entry.resolvingSymlinksInPath()
            : entry.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(entry.lastPathComponent)
        return fixedAliasURL(resolved, includingFinalEntry: followFinalLink)
    }

    public static func fixedAliasURL(_ url: URL, includingFinalEntry: Bool = true) -> URL {
        for prefix in ["/etc", "/tmp", "/var"] {
            if (includingFinalEntry && url.path == prefix) || url.path.hasPrefix(prefix + "/") {
                return URL(fileURLWithPath: "/private" + url.path)
            }
        }
        return url
    }

    public static func normalizeWorkspaceAlias(_ path: String, workspaceRoot: URL) -> String {
        if path == "workspace" || path == "workspace/" { return workspaceRoot.path }
        return path.hasPrefix("workspace/")
            ? workspaceRoot.appendingPathComponent(String(path.dropFirst("workspace/".count))).standardizedFileURL.path
            : path
    }

    public static func fileCandidate(_ raw: String, relativeTo base: URL, workspaceRoot: URL? = nil) -> URL {
        var path = fileSpelling(raw)
        if let workspaceRoot { path = normalizeWorkspaceAlias(path, workspaceRoot: workspaceRoot) }
        return (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
    }

    public static func fileSpelling(_ raw: String) -> String {
        let path: String
        if raw.lowercased().hasPrefix("file:"), let address = URL(string: raw), address.isFileURL {
            path = address.path
        } else {
            path = raw
        }
        return (path as NSString).expandingTildeInPath
    }

    @discardableResult
    public static func prepare(
        dataRoot: URL = defaultDataRoot(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) throws -> URL {
        let root = resolve(
            dataRoot: dataRoot,
            environment: environment,
            fileManager: fileManager
        )
        try fileManager.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        if (try fileManager.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue != 0o700 {
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        }
        return root
    }
}
