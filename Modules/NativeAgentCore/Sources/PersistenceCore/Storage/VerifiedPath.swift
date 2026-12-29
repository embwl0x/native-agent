import Foundation
import Darwin
import CryptoKit
// Blueprint: | `VerifiedPath.swift` | VerifiedPath owns symlink-refusing descriptor-relative path walks, opens and file transfers |

package enum VerifiedPath {

    package static func missingReadEvidence(_ path: URL) -> [String: JSONValue] {
        do {
            let ancestor = try nearestExistingDirectory(above: path)
            let next: JSONValue = .object(["tool": .string("app"), "input": .object([
                "action": .string("files.list"), "args": .object(["path": .string(ancestor.path)])])])
            return ["parent_exists": .bool(ancestor == path.deletingLastPathComponent()),
                "nearest_existing_ancestor": .string(ancestor.path), "next_call": next,
                "remedy": .object(["kind": .string("inspect"), "nearest_existing_ancestor": .string(ancestor.path),
                    "instruction": .string("This path is missing. List its nearest existing folder, \(ancestor.path), and choose a path from that result."),
                    "next_call": next])]
        } catch {
            let instruction = "The nearest existing folder could not be checked: \(error.localizedDescription). Restore access before continuing."
            return ["ancestor_lookup_error": .string(error.localizedDescription),
                "remedy": .object(["kind": .string("inspect"), "ancestor_lookup_error": .string(error.localizedDescription),
                    "instruction": .string(instruction), "next_call": .null])]
        }
    }

    private static func nearestExistingDirectory(above path: URL) throws -> URL {
        var ancestor = path.deletingLastPathComponent()
        while true {
            var metadata = stat()
            if unsafe stat(ancestor.path, &metadata) == 0 {
                if metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) { return ancestor }
            } else {
                let code = errno
                guard code == ENOENT || code == ENOTDIR else {
                    throw PersistenceCoreError.ioFailure("Could not inspect \(ancestor.path) (errno \(code)).")
                }
            }
            let parent = ancestor.deletingLastPathComponent()
            guard parent != ancestor else {
                throw PersistenceCoreError.ioFailure("No existing ancestor directory could be established for \(path.path).")
            }
            ancestor = parent
        }
    }

    package enum Failure: Error {
        case symlinkComponent(String)
        case notFound
        case posix(Int32)

        package var message: String {
            switch self {
            case .symlinkComponent(let component):
                return "Path component '\(component)' is a symbolic link; the authorized path changed after it was checked."
            case .notFound:
                return "File not found"
            case .posix(let code):
                return unsafe String(cString: strerror(code))
            }
        }

        package var code: String {
            switch self {
            case .symlinkComponent: return "path_not_allowed"
            case .notFound: return "file_not_found"
            case .posix: return "read_failed"
            }
        }
    }

    package struct Parent {
        package let fd: Int32
        package let name: String

        package func release() {
            _ = Darwin.close(fd)
        }
    }

    private static func classify(_ code: Int32, at fd: Int32, component: String, preservingNotDirectory: Bool = false) -> Failure {
        var metadata = stat()
        if unsafe fstatat(fd, component, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
           metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) {
            return .symlinkComponent(component)
        }
        switch code {
        case ELOOP: return .symlinkComponent(component)
        case ENOENT: return .notFound
        case ENOTDIR where !preservingNotDirectory: return .notFound
        default: return .posix(code)
        }
    }

    private static func walkPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        for prefix in ["/var", "/tmp", "/etc"] where path == prefix || path.hasPrefix(prefix + "/") {
            var linked = stat()
            var real = stat()
            guard unsafe lstat(prefix, &linked) == 0,
                  linked.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK),
                  unsafe lstat("/private" + prefix, &real) == 0,
                  real.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { continue }
            return "/private" + path
        }
        return path
    }

    package static func openParent(of url: URL, createIntermediates: Bool = false, preservingNotDirectory: Bool = false,
                                   onCreate: (String) -> Void = { _ in }) throws -> Parent {
        let components = walkPath(url).split(separator: "/").map(String.init)
        guard let final = components.last else { throw Failure.notFound }
        var fd = unsafe Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.posix(errno) }
        var walked = ""
        for component in components.dropLast() {
            walked += "/" + component
            var next = unsafe openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, createIntermediates, errno == ENOENT {
                do { try Task.checkCancellation() }
                catch { _ = Darwin.close(fd); throw error }
                if unsafe mkdirat(fd, component, 0o755) == 0 {
                    onCreate(walked)
                } else if errno != EEXIST {
                    let failure = Failure.posix(errno)
                    _ = Darwin.close(fd)
                    throw failure
                }
                next = unsafe openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard next >= 0 else {
                let failure = classify(errno, at: fd, component: component, preservingNotDirectory: preservingNotDirectory)
                _ = Darwin.close(fd)
                throw failure
            }
            _ = Darwin.close(fd)
            fd = next
        }
        return Parent(fd: fd, name: final)
    }

    package static func entryMetadata(_ url: URL) throws -> stat? {
        var info = stat()
        if url.standardizedFileURL.path == "/" {
            guard unsafe lstat("/", &info) == 0 else { throw Failure.posix(errno) }
        } else {
            let parent: Parent
            do { parent = try openParent(of: url, preservingNotDirectory: true) }
            catch Failure.notFound { return nil }
            defer { parent.release() }
            guard unsafe fstatat(parent.fd, parent.name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                let code = errno
                if code == ENOENT { return nil }
                throw Failure.posix(code)
            }
        }
        return info
    }

    package static func openFinal(_ parent: Parent, flags: Int32, mode: mode_t = 0, preservingNotDirectory: Bool = false) throws -> Int32 {
        let fd = unsafe openat(parent.fd, parent.name, flags | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw classify(errno, at: parent.fd, component: parent.name, preservingNotDirectory: preservingNotDirectory) }
        return fd
    }

    package static func open(_ url: URL, flags: Int32, mode: mode_t = 0, preservingNotDirectory: Bool = false) throws -> Int32 {
        if url.standardizedFileURL.path == "/" {
            let fd = unsafe Darwin.open("/", flags | O_NOFOLLOW | O_CLOEXEC, mode)
            guard fd >= 0 else { throw Failure.posix(errno) }
            return fd
        }
        let parent = try openParent(of: url, preservingNotDirectory: preservingNotDirectory)
        defer { parent.release() }
        return try openFinal(parent, flags: flags, mode: mode, preservingNotDirectory: preservingNotDirectory)
    }

    package static func confirmNoSymlink(_ url: URL) throws {
        let fd = try open(url, flags: O_RDONLY | O_NONBLOCK)
        _ = Darwin.close(fd)
    }

    @discardableResult
    package static func transfer(from source: URL, to target: URL, copy: Bool, overwrite: Bool, restoring: String? = nil, onCreate: (String) -> Void = { _ in }) throws
        -> (source: PhysiologySelfWriteRegistry.FileGeneration, target: PhysiologySelfWriteRegistry.FileGeneration?) {
        try Task.checkCancellation()
        let from = try openParent(of: source)
        defer { from.release() }
        var metadata = stat()
        guard unsafe fstatat(from.fd, from.name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else { throw Failure.posix(errno) }
        guard [mode_t(S_IFREG), mode_t(S_IFDIR), mode_t(S_IFLNK)].contains(metadata.st_mode & mode_t(S_IFMT)),
              !copy || metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSLocalizedDescriptionKey:
                copy ? "Copy requires a regular file. Folder copies are not supported."
                    : "Source must be a regular file, folder or symbolic link; special files are not transferred."])
        }
        let sourceGeneration = PhysiologySelfWriteRegistry.FileGeneration.from(metadata)
        let to = try openParent(of: target, createIntermediates: restoring == nil, onCreate: onCreate)
        defer { to.release() }
        if !overwrite {
            if unsafe fstatat(to.fd, to.name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 { throw Failure.posix(EEXIST) }
            guard errno == ENOENT else { throw Failure.posix(errno) }
        }
        let flags = overwrite ? UInt32(0) : UInt32(RENAME_EXCL)
        if copy {
            let sourceFD = try openFinal(from, flags: O_RDONLY | O_NONBLOCK)
            defer { _ = Darwin.close(sourceFD) }
            guard unsafe fstat(sourceFD, &metadata) == 0, metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                throw CocoaError(.fileReadUnsupportedScheme,
                    userInfo: [NSLocalizedDescriptionKey: "Copy requires a regular file. Folder copies are not supported."])
            }
            let temporary = ".\(UUID().uuidString).copy"
            try Task.checkCancellation()
            let targetFD = unsafe openat(to.fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard targetFD >= 0 else { throw Failure.posix(errno) }
            defer { _ = Darwin.close(targetFD); _ = unsafe unlinkat(to.fd, temporary, 0) }
            guard fcopyfile(sourceFD, targetFD, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else { throw Failure.posix(errno) }
            let expected = PhysiologySelfWriteRegistry.FileGeneration.read(targetFD)
            try Task.checkCancellation()
            guard unsafe renameatx_np(to.fd, temporary, to.fd, to.name, flags) == 0 else { throw Failure.posix(errno) }
            return (.from(metadata), expected?.afterRename(to: to))
        } else {
            try Task.checkCancellation()
            if let restoring {
                guard !overwrite, unsafe fstatat(from.fd, from.name, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
                      identity(metadata) == restoring else { throw Failure.posix(ESTALE) }
            }
            guard unsafe renameatx_np(from.fd, from.name, to.fd, to.name, flags) == 0 else { throw Failure.posix(errno) }
            return (.absent, sourceGeneration.afterRename(to: to))
        }
    }
}
