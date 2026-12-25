import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import DeskCore
import MacNerves
// Blueprint: | `Projects.swift` | Places of work by name or path, newest first, with linked checkouts gathered under their repository |

enum Projects {
    struct Place: Sendable {
        let name: String
        let path: String
        var lastWorked: Date
        var by: String
        let repository: Bool
        var worked = false
        var remotes = [String: String]()
        var remote: String? { remotes["origin"] ?? remotes.sorted { $0.key < $1.key }.first?.value }
        var checkouts: Set<String> = []
        var unavailable: String?

        func contains(_ folder: String) -> Bool {
            folder == path || folder.hasPrefix(path + "/") || checkouts.contains { folder == $0 || folder.hasPrefix($0 + "/") }
        }
    }

    struct Catalog: Sendable {
        let places: [Place]
        let gaps: Set<String>
        let git: Git
    }

    static func read(dataRoot: URL, turn: Turn, name: String? = nil) async throws -> [Place] {
        try await catalog(dataRoot: dataRoot, turn: turn, name: name).places
    }

    @concurrent static func roots(dataRoot: URL, turn: Turn, surface: String, job: AgentJob? = nil,
                                  checkout: String? = nil) async throws -> (places: [Place], gaps: Set<String>) {
        let tools = ToolDispatcher(dataRoot: dataRoot)
        guard Presences.shown(to: turn), !turn.fileAccessCeiling.workspace,
              try await tools.fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed else {
            throw JobRefusal("I need a trusted turn with Full Mac file access to look across projects.")
        }
        var observed = Sources(root: dataRoot)
        if let job, let path = job.place?.path ?? job.sessionFolder {
            observed.add(path, job.updatedAt, job.agent)
        } else { observed = try await sources(dataRoot, turn: turn) }
        var gaps = observed.gaps
        var places = [String: Place]()
        let workspace = NativeAgentWorkspaceRoot.resolve(dataRoot: dataRoot).path
        func include(_ path: String, _ activity: Activity?) throws {
            try Task.checkCancellation()
            let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            if NativeAgentWorkspaceRoot.relativePath(folder.path, under: dataRoot.path) != nil,
               NativeAgentWorkspaceRoot.relativePath(folder.path, under: workspace) == nil { return }
            do {
                if try gather(folder, activity, dataRoot: dataRoot, turn: turn, into: &places), activity != nil {
                    observed.remember(folder, as: path)
                }
            } catch { gaps.insert("unreadable project folders") }
        }
        for (path, activity) in observed.folders { try include(path, activity) }
        if let checkout, checkout.hasPrefix("/"), !checkout.utf8.contains(0), places[checkout] == nil,
           !places.values.contains(where: { $0.checkouts.contains(checkout) }) {
            try include(checkout, nil)
        }
        for inner in places.values.filter({ !$0.repository }).sorted(by: { $0.path.count < $1.path.count }) {
            guard let outer = places.values.first(where: { !$0.repository && inner.path.hasPrefix($0.path + "/") }) else { continue }
            places[inner.path] = nil
            if outer.lastWorked < inner.lastWorked {
                places[outer.path]?.lastWorked = inner.lastWorked
                places[outer.path]?.by = inner.by
            }
        }
        return (Array(places.values), gaps)
    }

    @concurrent static func catalog(dataRoot: URL, turn: Turn, name: String?, surface: String = "chat", job: AgentJob? = nil) async throws -> Catalog {
        let (places, gaps) = try await roots(dataRoot: dataRoot, turn: turn, surface: surface, job: job, checkout: name)
        let git = Git(dataRoot: dataRoot, turn: turn)
        let matches = places.filter { place in
            guard let name else { return true }
            return place.name.caseInsensitiveCompare(name) == .orderedSame || place.path == name || place.checkouts.contains(name)
        }
        let located = await withTaskGroup(of: Place.self, returning: [Place].self) { group in
            for place in matches {
                group.addTask {
                    guard place.repository else { return place }
                    var result = place
                    do { try await git.locate(&result) }
                    catch { result.unavailable = "I couldn't read the configured remotes." }
                    return result
                }
            }
            var rows = [Place]()
            for await place in group { rows.append(place) }
            return rows.sorted { ($0.lastWorked, $0.path) > ($1.lastWorked, $1.path) }
        }
        try Task.checkCancellation()
        return Catalog(places: located, gaps: gaps, git: git)
    }

    static func registered(_ place: Place, git: Git, dataRoot: URL, turn: Turn) async -> Place {
        var place = place
        do {
            for record in try await git.local(place.path, ["worktree", "list", "--porcelain", "-z"]).components(separatedBy: "\0\0") {
                let fields = record.split(separator: "\0")
                guard let path = fields.first(where: { $0.hasPrefix("worktree ") })?.dropFirst("worktree ".count),
                      !fields.contains(where: { $0.hasPrefix("prunable") }) else { continue }
                let folder = URL(fileURLWithPath: String(path), isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
                guard folder.path != place.path, !place.checkouts.contains(folder.path) else { continue }
                var found = [place.path: place]
                if try gather(folder, nil, dataRoot: dataRoot, turn: turn, into: &found),
                   let kept = found[place.path] { place.checkouts = kept.checkouts }
            }
        } catch { place.unavailable = place.unavailable ?? "I couldn't read every linked checkout." }
        return place
    }

    static func allowed(_ url: URL, dataRoot: URL, turn: Turn) throws -> Bool {
        guard MacControlSensitivePathFence.reason(forPath: url.path) == nil,
              !connectorPathIsSensitiveData(url, dataRoot: dataRoot, turn: turn) else { return false }
        return try !MacControlSensitivePathFence.isCredentialPath(url, dataRoot: dataRoot)
    }

    private static func isOpen(_ path: String, dataRoot: URL) -> Bool {
        let home = InstallPaths.current.home.path, workspace = NativeAgentWorkspaceRoot.resolve(dataRoot: dataRoot).path
        if path.hasPrefix(workspace + "/") { return true }
        guard path != workspace, path.hasPrefix(home + "/") || path.hasPrefix("/Volumes/") else { return false }
        if path.hasPrefix(home + "/Library/"), !path.hasPrefix(home + "/Library/Mobile Documents/") { return false }
        return !path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    private static func link(_ file: URL, relativeTo base: URL, prefix: String = "") throws -> URL {
        let handle = try FileSystemActions.openRegularReadHandle(file)
        defer { try? handle.close() }
        guard let data = try handle.readToEnd(), let text = String(data: data, encoding: .utf8), text.hasPrefix(prefix) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let path = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .newlines)
        guard !path.isEmpty, !path.utf8.contains(0) else { throw CocoaError(.fileReadCorruptFile) }
        return URL(fileURLWithPath: path, isDirectory: true, relativeTo: base).absoluteURL.standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func gather(_ folder: URL, _ activity: Activity?, dataRoot: URL, turn: Turn, into places: inout [String: Place]) throws -> Bool {
        let home = InstallPaths.current.home.path
        guard folder.path != "/", folder.path != home, try allowed(folder, dataRoot: dataRoot, turn: turn) else { return false }
        var root = folder
        var checkout: String?
        var repository = false
        while root.path != "/" {
            let marker = root.appendingPathComponent(".git", isDirectory: false)
            var info = stat()
            if unsafe lstat(marker.path, &info) != 0 {
                guard errno == ENOENT else { throw CocoaError(.fileReadUnknown) }
                root.deleteLastPathComponent()
                continue
            }
            repository = true
            if info.st_mode & S_IFMT != S_IFDIR {
                let git = try link(marker, relativeTo: root, prefix: "gitdir: ")
                guard try allowed(git, dataRoot: dataRoot, turn: turn) else { throw CocoaError(.fileReadNoPermission) }
                let common = git.appendingPathComponent("commondir", isDirectory: false)
                if SnapshotTailOpLog.fileStamp(common) != .absent {
                    let shared = try link(common, relativeTo: git)
                    guard shared.lastPathComponent == ".git",
                          git.deletingLastPathComponent().path == shared.appendingPathComponent("worktrees").path,
                          try link(git.appendingPathComponent("gitdir"), relativeTo: git).path == marker.path else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    checkout = root.path
                    root = shared.deletingLastPathComponent()
                }
            }
            break
        }
        guard let activity else {
            guard checkout == folder.path, places[root.path]?.repository == true else { return false }
            places[root.path]?.checkouts.insert(folder.path)
            return true
        }
        if !repository {
            guard activity.worked, isOpen(folder.path, dataRoot: dataRoot) else { return false }
            root = folder
        }
        guard root.path != "/", root.path != home, !DeskThing.isScratch(root.path),
              root.path != "/private/tmp", try root == folder || allowed(root, dataRoot: dataRoot, turn: turn) else { return false }
        var place = places[root.path] ?? Place(name: root.lastPathComponent, path: root.path, lastWorked: activity.at,
                                               by: activity.by, repository: repository)
        if place.worked == activity.worked ? place.lastWorked < activity.at : activity.worked {
            place.lastWorked = activity.at
            place.by = activity.by
            place.worked = activity.worked
        }
        if let checkout { place.checkouts.insert(checkout) }
        places[root.path] = place
        return true
    }
}
