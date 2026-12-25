import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `LockSidecars.swift` | What an earlier version's lock file is, for the clearing and for a copy alike: empty or one process number, in a folder the app writes; each is cleared only while held here, and the root is marked when the pass is whole |

public enum LockSidecars {
    private static let mark = "app.nativeagent.sidecars-cleared"
    private static let ending = ".lock"
    private static let apart: Set<String> = ["backups", "workspace", "codex_child_home", "make", "abilities"]

    public static func isSidecar(_ url: URL, at path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard let top = parts.first, !apart.contains(String(top)),
              let name = parts.last, name.hasSuffix(ending), name != "run.lock" else { return false }
        if name.hasPrefix("."),
           name.count == ending.count || !FileManager.default.fileExists(atPath: String(url.path.dropLast(ending.count))) { return false }
        guard let file = OwnedFD(raw: unsafe Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)),
              namesOnlyAProcess(file.raw) else { return false }
        var folder = url.deletingLastPathComponent()
        for _ in parts.dropLast() {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return false }
            folder.deleteLastPathComponent()
        }
        return true
    }

    private static func namesOnlyAProcess(_ file: Int32) -> Bool {
        var bytes = [UInt8](repeating: 0, count: 16)
        let count = unsafe bytes.withUnsafeMutableBytes { unsafe pread(file, $0.baseAddress, $0.count, 0) }
        guard count >= 0, count < bytes.count else { return false }
        let named = bytes.prefix(count)
        let digits = named.last == UInt8(ascii: "\n") ? named.dropLast() : named
        return named.isEmpty || (!digits.isEmpty && digits.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
    }

    @concurrent public static func clearOnce(in root: URL) async {
        guard RootHold.holds(root.path + "/"), unsafe getxattr(root.path, mark, nil, 0, 0, 0) < 0 else { return }
        let pass = clear(root)
        guard pass.whole else {
            nativeLog("[locks] %d old lock files cleared; the rest are left for the next launch", pass.cleared)
            return
        }
        if unsafe setxattr(root.path, mark, "1", 1, 0, 0) != 0 {
            nativeLog("[locks] the cleared root could not be marked: POSIX %d", errno)
        }
        nativeLog("[locks] %d old lock files cleared", pass.cleared)
    }

    private static func clear(_ root: URL) -> (cleared: Int, whole: Bool) {
        var cleared = 0, whole = true
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
            errorHandler: { _, _ in
                whole = false
                return true
            }) else { return (0, false) }
        while let url = walk.nextObject() as? URL {
            if Task.isCancelled { return (cleared, false) }
            let name = url.lastPathComponent
            if name == ".git" || (walk.level == 1 && apart.contains(name)) {
                walk.skipDescendants()
                continue
            }
            guard name.hasSuffix(ending),
                  isSidecar(url, at: url.pathComponents.suffix(walk.level).joined(separator: "/")) else { continue }
            if (try? clear(sidecar: url.path)) == true { cleared += 1 } else { whole = false }
        }
        return (cleared, whole)
    }

    private static func clear(sidecar path: String) throws -> Bool {
        guard let held = OwnedFD(raw: unsafe Darwin.open(path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)),
              try tryAcquireSidecar(held.raw, at: path), namesOnlyAProcess(held.raw),
              try sidecarIsCurrent(held.raw, at: path) else { return false }
        return unsafe unlink(path) == 0
    }
}
