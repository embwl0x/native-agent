import SenseCore
import Foundation
import CryptoKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import Darwin
// Blueprint: | `FileSystemActions+Mutation.swift` | Guarded write, transfer and Trash operations |
extension FileSystemActions {
    private static func echo(_ ctx: ConnectorActionContext) -> PhysiologySelfWriteRegistry.Echo? {
        guard let origin = ctx.turn?[ActConsequences.self] else { return nil }
        return { url, generation in
            let version = generation.exists ? generation.membership.description : "gone"
            origin.observed(.init("files", object: url.path, version: version))
        }
    }

    static func isLink(_ entry: URL) -> Bool {
        (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }
    static func entryFolderRefusal(_ entry: URL, _ ctx: ConnectorActionContext) -> JSONValue? {
        guard isLink(entry) else { return nil }
        let folder = entry.deletingLastPathComponent()
        let allowed = allowedRoots(ctx, write: true)
        if !allowed.isEmpty && !isWithinRoots(folder, allowed) {
            return errResult("Path '\(entry.path)' is outside writable sandbox roots: \(rootsRepr(allowed))", code: "path_not_allowed")
        }
        if isSensitiveDataPath(folder, ctx) {
            return errResult("Path '\(entry.path)' is under a sensitive data sub-tree. Use the app's own actions for this data instead.",
                             code: "path_not_allowed")
        }
        if let reason = MacControlSensitivePathFence.protectedSystemMutationReason(forPath: entry.path, write: true) {
            return errResult(reason, code: "path_not_allowed")
        }
        return nil
    }
    static func mutationRefusal(_ resolved: URL, _ ctx: ConnectorActionContext, write: Bool = true) -> JSONValue? {
        if write, ctx.turn?.fileAccessCeiling.readOnly == true {
            return errResult("request.fileAccess=read_only blocks file changes. The request issuer must resubmit with write access.",
                code: "path_not_allowed")
        }
        if ctx.appDataWrite != nil, write {
            let dataRoot = ctx.dataRoot ?? PersistenceCore.defaultDataRoot()
            let protected = (Array(connectorSensitiveDataSubpaths) + connectorPartPrivateDataSubpaths + CapabilityLifecycle.protectedStores)
                .map { dataRoot.appendingPathComponent($0) }
                + [ctx.personaRoot ?? PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)]
            let target = NativeAgentWorkspaceRoot.canonicalFileURL(resolved).path.lowercased()
            if protected.contains(where: {
                let store = NativeAgentWorkspaceRoot.canonicalFileURL($0).path.lowercased()
                return NativeAgentWorkspaceRoot.relativePath(target, under: store) != nil
                    || NativeAgentWorkspaceRoot.relativePath(store, under: target) != nil
            }) {
                return errResult("The path reaches a protected app store or executable authority.", code: "path_not_allowed")
            }
        }
        if write {
            do {
                try CapabilityLifecycle.requireFileMutation(resolved,
                    dataRoot: ctx.dataRoot ?? PersistenceCore.defaultDataRoot(),
                    personaRoot: ctx.personaRoot, turn: ctx.turn)
            } catch { return errResult(error.localizedDescription, code: "path_not_allowed") }
        }
        let allowed = allowedRoots(ctx, write: write)
        if ((ctx.fileAccess["sandbox"]?.stringValue ?? "") == "read-only" || (ctx.fileAccess["mode"]?.stringValue ?? "") == "read_only"),
           !(ctx.appDataWrite == true && ctx.dataRoot.map { isWithinRoots(resolved, [$0]) } == true) {
            return errResult("Sandbox is read-only — cannot write files. Request write access for this session.", code: "path_not_allowed")
        }
        if !allowed.isEmpty && !isWithinRoots(resolved, allowed) {
            return errResult("Path '\(resolved.path)' is outside writable sandbox roots: \(rootsRepr(allowed))", code: "path_not_allowed")
        }
        if isSensitiveDataPath(resolved, ctx) {
            return errResult("Path '\(resolved.path)' is under a sensitive data sub-tree. Use the app's own actions for this data instead.",
                             code: "path_not_allowed")
        }
        if let reason = MacControlSensitivePathFence.protectedSystemMutationReason(forPath: resolved.path, write: write) {
            return errResult(reason, code: "path_not_allowed")
        }
        return nil
    }

    static func publishNewAttachment(_ data: Data, at target: URL) throws {
        try Task.checkCancellation()
        let parent = try VerifiedPath.openParent(of: target, createIntermediates: true)
        defer { parent.release() }

        func occupiedDestination() throws -> Bool {
            var metadata = stat()
            guard unsafe fstatat(parent.fd, parent.name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return false }
                throw VerifiedPath.Failure.posix(errno)
            }
            if metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) {
                throw VerifiedPath.Failure.symlinkComponent(parent.name)
            }
            return true
        }

        guard try !occupiedDestination() else { throw VerifiedPath.Failure.posix(EEXIST) }
        let temporary = ".nativeagent-\(UUID().uuidString).tmp"
        guard unsafe mkdirat(parent.fd, temporary, 0o700) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { _ = unsafe unlinkat(parent.fd, temporary, AT_REMOVEDIR) }
        let staging = unsafe openat(parent.fd, temporary, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard staging >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.close(staging) }
        let stagedName = "attachment"
        let fd = unsafe openat(staging, stagedName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = unsafe unlinkat(staging, stagedName, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        var written = stat()
        guard unsafe fstat(fd, &written) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        func matchesWrittenFile(in directory: Int32, name: String) -> Bool {
            var entry = stat()
            return unsafe fstatat(directory, name, &entry, AT_SYMLINK_NOFOLLOW) == 0
                && entry.st_dev == written.st_dev && entry.st_ino == written.st_ino && entry.st_size == written.st_size
                && entry.st_mtimespec.tv_sec == written.st_mtimespec.tv_sec && entry.st_mtimespec.tv_nsec == written.st_mtimespec.tv_nsec
        }
        guard written.st_size == data.count, matchesWrittenFile(in: staging, name: stagedName) else {
            throw ToolFailureError("The staged attachment changed before publication.", effects: .none, code: "attachment_save_failed")
        }
        try Task.checkCancellation()
        guard unsafe renameatx_np(staging, stagedName, parent.fd, parent.name, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { _ = try occupiedDestination() }
            throw VerifiedPath.Failure.posix(code)
        }
        guard matchesWrittenFile(in: parent.fd, name: parent.name) else {
            throw ToolFailureError("The attachment destination changed during publication. Inspect the destination before retrying.",
                effects: .unknown, owner: target.path, code: "attachment_save_unconfirmed", recovery: .inspect)
        }
    }

    static func trashFile(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        let rawPath = input["path"]?.stringValue ?? ""
        guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return errResult("path is required", code: "bad_input")
        }
        let dataRoot = ctx.dataRoot ?? PersistenceCore.defaultDataRoot()
        let entry = NativeAgentWorkspaceRoot.resolveFileEntryPath(rawPath, dataRoot: dataRoot)

        func refusal(for entry: URL) -> JSONValue? {
            let resolved = NativeAgentWorkspaceRoot.canonicalFileURL(entry)
            if let refusal = entryFolderRefusal(entry, ctx) ?? mutationRefusal(resolved, ctx) { return refusal }
            if isWithinRoots(dataRoot, [resolved]) {
                return errResult("Cannot trash NativeAgent's data root or a folder containing it.", code: "path_not_allowed")
            }
            return nil
        }
        if let refusal = refusal(for: entry) { return refusal }

        func trashFailure(_ reason: String, error: NSError? = nil) -> JSONValue {
            let cause = error?.userInfo[NSUnderlyingErrorKey] as? NSError
            let detail = [reason, error?.localizedDescription, cause?.localizedDescription].compactMap { $0 }.joined(separator: " ")
            return errResult("Could not move '\(entry.path)' to the Trash where it can be restored. \(detail) Do not delete it as a substitute.",
                code: "trash_failed", path: entry)
        }

        let cancelled = errResult("The move to the Trash was cancelled.", code: "cancelled", path: entry)
        func moveToTrash(_ entry: URL) -> JSONValue {
            guard !Task.isCancelled else { return cancelled }
            do {
                let mutation = PhysiologySelfWriteRegistry.shared.beginMutation(at: [entry], echo: echo(ctx))
                defer { mutation.release() }
                let moved = try VerifiedPath.trash(entry)
                let seen = PhysiologySelfWriteRegistry.shared.confirm(.absent, at: entry, mutation: mutation.id)
                return told(FileTrashed(entry, trashPath: moved.path, seen: seen),
                            moved.identity.map { ["trash_identity": .string($0)] } ?? [:])
            } catch {
                return trashFailure("macOS could not perform the move.", error: error as NSError)
            }
        }

        guard !isLink(entry), (try? entry.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true else {
            return moveToTrash(entry)
        }
        guard !Task.isCancelled else { return cancelled }
        var coordinationError: NSError?
        var result: JSONValue?
        unsafe NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: entry, options: .withoutChanges,
            writingItemAt: entry, options: .forMoving, error: &coordinationError) { _, coordinatedEntry in
            guard coordinatedEntry.path.utf8.elementsEqual(entry.path.utf8) else {
                result = trashFailure("The iCloud document moved during file coordination. Check its current path before trying again.")
                return
            }
            result = refusal(for: coordinatedEntry) ?? moveToTrash(coordinatedEntry)
        }
        return result ?? trashFailure("macOS did not grant coordinated access to the iCloud document.", error: coordinationError)
    }
    static func transferFile(_ input: [String: JSONValue], _ ctx: ConnectorActionContext, copy: Bool) -> JSONValue {
        var made: [String] = []
        let result = attemptTransfer(input, ctx, copy: copy, made: &made)
        return leaving(made, in: result)
    }

    private static func attemptTransfer(_ input: [String: JSONValue], _ ctx: ConnectorActionContext, copy: Bool, made: inout [String]) -> JSONValue {
        let path = input["path"]?.stringValue ?? "", destination = (input["destination"]?.stringValue ?? "")
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return errResult("path and destination are required; destination is the complete new path, including the filename.", code: "bad_input")
        }
        if let overwrite = input["overwrite"], overwrite != .null {
            guard case .bool = overwrite else { return errResult("overwrite must be true or false.", code: "bad_input") }
        }
        let dataRoot = ctx.dataRoot ?? PersistenceCore.defaultDataRoot()
        let resolvedSource = NativeAgentWorkspaceRoot.resolveFileMutationPath(path, dataRoot: dataRoot)
        let resolvedTarget = NativeAgentWorkspaceRoot.resolveFileMutationPath(destination, dataRoot: dataRoot)
        let source = copy ? resolvedSource : NativeAgentWorkspaceRoot.resolveFileEntryPath(path, dataRoot: dataRoot)
        let target = copy ? resolvedTarget : NativeAgentWorkspaceRoot.resolveFileEntryPath(destination, dataRoot: dataRoot)
        if !copy, let refusal = entryFolderRefusal(source, ctx) ?? entryFolderRefusal(target, ctx) { return refusal }
        for url in [resolvedSource, resolvedTarget] {
            if let refusal = mutationRefusal(url, ctx, write: !copy || url == resolvedTarget) { return refusal }
        }
        guard source != target, (!copy && isLink(source)) || !isWithinRoots(target, [source]),
              !isWithinRoots(dataRoot, [resolvedSource]) else {
            return errResult(
                "Cannot transfer an item onto itself, into itself, or transfer NativeAgent's data root or a folder containing it.", code: "path_not_allowed")
        }
        if isWithinRoots(source, [dataRoot]) || isWithinRoots(target, [dataRoot]),
           (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            var unreadable: URL?
            let tree = FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil) { url, _ in unreadable = url; return false }
            while let url = tree?.nextObject() as? URL {
                guard let relative = NativeAgentWorkspaceRoot.relativePath(url.path, under: source.path), !relative.isEmpty else { unreadable = url; break }
                if isSensitiveDataPath(source.appendingPathComponent(relative), ctx) || isSensitiveDataPath(target.appendingPathComponent(relative), ctx) {
                    return errResult("""
                        Path '\(source.path)/\(relative)' is under a sensitive data sub-tree, so the folder holding it is not moved. Move the other \
                        files individually.
                        """, code: "path_not_allowed")
                }
            }
            if tree == nil || unreadable != nil {
                return errResult("""
                    '\((unreadable ?? source).path)' does not read, so what the folder holds cannot be checked and it is not moved. Move the \
                    files you can read individually.
                    """, code: "path_not_allowed")
            }
        }
        do {
            let mutation = PhysiologySelfWriteRegistry.shared.beginMutation(at: copy ? [target] : [source, target], echo: echo(ctx))
            defer { mutation.release() }
            let expected: (source: PhysiologySelfWriteRegistry.FileGeneration, target: PhysiologySelfWriteRegistry.FileGeneration?)
            if let returning = ctx.turn?[TrashReturn.self] {
                guard !copy, input["overwrite"] != .bool(true) else { return errResult("Put back never replaces an item.") }
                expected = try returning.move(from: source, to: target, root: dataRoot)
            } else {
                expected = try VerifiedPath.transfer(from: source, to: target, copy: copy, overwrite: input["overwrite"] == .bool(true),
                                                     onCreate: { made.append($0) })
            }
            return told(FileMoved(from: source, to: target, seen: [
                PhysiologySelfWriteRegistry.shared.confirm(expected.target, at: target, mutation: mutation.id),
                PhysiologySelfWriteRegistry.shared.confirm(expected.source, at: source, mutation: mutation.id, stamp: !copy),
            ]), ctx.turn?[TrashReturn.self] == nil ? [:] : ["changed": .bool(true)])
        } catch VerifiedPath.Failure.posix(EEXIST) {
            return errResult(
                "Destination already exists. Choose another path or set overwrite:true only when replacement was requested.", code: "destination_exists")
        } catch VerifiedPath.Failure.posix(EXDEV) {
            return errResult("""
                Move requires source and destination on the same filesystem. Copy the file explicitly before deciding whether to trash the \
                original.
                """, code: "cross_device_move")
        } catch is CancellationError {
            return errResult("The \(copy ? "copy" : "move") stopped before it was made; the item is still where it was.", code: "cancelled")
        } catch let failure as VerifiedPath.Failure { return errResult(failure.message, code: failure.code) }
        catch { return errResult(error.localizedDescription, code: "transfer_failed") }
    }

    private static func leaving(_ made: [String], in result: JSONValue) -> JSONValue {
        guard !made.isEmpty, case .object(var fields) = result, fields["ok"] == .bool(false) else { return result }
        let reason = fields["error"]?.stringValue ?? ""
        fields["error"] = .string(reason + (reason.hasSuffix(".") ? " " : ". ") + "Made on the way and still there: " + made.joined(separator: ", ") + ".")
        fields["remaining"] = .array(made.map(JSONValue.string))
        return .object(fields)
    }

    private static func appendReader(_ parent: VerifiedPath.Parent, matching opened: stat) -> FileHandle? {
        guard let fd = try? VerifiedPath.openFinal(parent, flags: O_RDONLY | O_NONBLOCK) else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard unsafe fstat(fd, &info) == 0, info.st_dev == opened.st_dev, info.st_ino == opened.st_ino else { return nil }
        return handle
    }

    private static func appendDigest(_ reader: FileHandle?, length: Int64, appending tail: Data = Data(), stoppable: Bool = true) -> SHA256.Digest? {
        guard let reader else { return nil }
        do {
            try reader.seek(toOffset: 0)
            var digest = SHA256()
            var remaining = length
            while remaining > 0 {
                guard !stoppable || !Task.isCancelled else { return nil }
                guard let chunk = try reader.read(upToCount: Int(min(remaining, 64 * 1024))), !chunk.isEmpty else { return nil }
                digest.update(data: chunk)
                remaining -= Int64(chunk.count)
            }
            guard !stoppable || !Task.isCancelled else { return nil }
            digest.update(data: tail)
            return digest.finalize()
        } catch { return nil }
    }

    static let invalidWriteAppend = "append must be true or false, or omitted for replacement."

    static func writeAppend(_ value: JSONValue?) -> Bool? {
        guard let value else { return false }
        return value.boolValue
    }

    static func writeFile(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        var made: [String] = []
        let result = attemptWrite(input, ctx, made: &made)
        return leaving(made, in: result)
    }

    private static func attemptWrite(_ input: [String: JSONValue], _ ctx: ConnectorActionContext, made: inout [String]) -> JSONValue {
        let rawPath = input["path"]?.stringValue ?? ""
        if rawPath.isEmpty { return errResult("path is required", code: "bad_input") }
        guard let contentVal = input["content"], !isNull(contentVal) else {
            return errResult("content is required", code: "bad_input")
        }
        let content: String
        do { content = try jsonToStr(contentVal) }
        catch { return errResult("Content could not be serialized: \(error.localizedDescription)", code: "bad_input") }
        guard let append = writeAppend(input["append"]) else {
            return errResult(invalidWriteAppend, code: "bad_input")
        }
        let expectedHash: String?
        let blankHash: Bool = {
            if case .string(let s)? = input["expected_content_sha256"] {
                return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return false
        }()
        if let value = input["expected_content_sha256"], value != .null, !blankHash {
            guard case .string(let hash) = value, hash.count == 64,
                  hash.unicodeScalars.allSatisfy({ (48...57).contains($0.value) || (97...102).contains($0.value) }) else {
                return errResult("expected_content_sha256 must be a 64-character lowercase hex SHA-256, or omitted.", code: "bad_input")
            }
            guard !append else {
                return errResult("expected_content_sha256 guards a replacement; it cannot be used with append=true.", code: "bad_input")
            }
            expectedHash = hash
        } else { expectedHash = nil }
        let dataRoot = ctx.dataRoot ?? PersistenceCore.defaultDataRoot()
        let resolved = NativeAgentWorkspaceRoot.resolveFileMutationPath(rawPath, dataRoot: dataRoot)
        if let refusal = mutationRefusal(resolved, ctx) { return refusal }
        let beforeContent: String?
        let confirmation: PhysiologySelfWriteRegistry.Confirmation
        let data = Data(content.utf8)
        do {
            try Task.checkCancellation()
            let verified = try VerifiedPath.openParent(of: resolved, createIntermediates: expectedHash == nil, onCreate: { made.append($0) })
            defer { verified.release() }
            try Task.checkCancellation()
            let result = if append {
                try appendFile(data, to: resolved, under: verified, ctx, made: &made)
            } else {
                try replaceFile(data, at: resolved, under: verified, ctx, expectedHash: expectedHash)
            }
            switch result {
            case .refused(let failure): return failure
            case .written(let seen, let previous): confirmation = seen; beforeContent = previous
            }
        } catch is CancellationError {
            return errResult(append ? "The append stopped before it wrote its text."
                : "The write stopped before it was published; nothing at that path changed.", code: "cancelled")
        } catch let failure as VerifiedPath.Failure {
            return errResult(failure.message, code: failure.code)
        } catch {
            return errResult(error.localizedDescription)
        }
        let matched = if case .matched = confirmation { true } else { false }
        return told(FileWritten(resolved, bytesWritten: data.count, append: append,
            contentSha256: !append && matched ? SHA256Hex.of(data) : nil,
            beforeContent: append ? nil : beforeContent.map { String($0.prefix(8000)) },
            afterContent: append ? nil : String(content.prefix(8000)), seen: confirmation))
    }

    private enum WriteOutcome {
        case refused(JSONValue)
        case written(PhysiologySelfWriteRegistry.Confirmation, String?)
    }

    private static func appendFile(_ data: Data, to resolved: URL, under verified: VerifiedPath.Parent,
                                   _ ctx: ConnectorActionContext, made: inout [String]) throws -> WriteOutcome {
        let mutation = PhysiologySelfWriteRegistry.shared.beginMutation(at: [resolved], echo: echo(ctx))
        defer { mutation.release() }
        let fd: Int32
        var unsettledNewFile = false
        do {
            fd = try VerifiedPath.openFinal(
                verified, flags: O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_NONBLOCK, mode: 0o666)
            unsettledNewFile = true
            made.append(resolved.path)
        } catch VerifiedPath.Failure.posix(EEXIST) {
            fd = try VerifiedPath.openFinal(
                verified, flags: O_WRONLY | O_APPEND | O_NONBLOCK)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        defer {
            if unsettledNewFile {
                _ = PhysiologySelfWriteRegistry.shared.confirm(PhysiologySelfWriteRegistry.FileGeneration.read(fd), at: resolved, mutation: mutation.id)
            }
        }
        var metadata = stat()
        guard unsafe fstat(fd, &metadata) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              metadata.st_nlink == 1 else {
            return .refused(errResult("Append requires a regular file without hard links.", code: "path_not_allowed"))
        }
        let before = PhysiologySelfWriteRegistry.FileGeneration.from(metadata)
        let reader = appendReader(verified, matching: metadata)
        let expected = appendDigest(reader, length: before.size, appending: data)
        if let refusal = mutationRefusal(resolved, ctx) { return .refused(refusal) }
        let ready = PhysiologySelfWriteRegistry.FileGeneration.read(fd)
        try Task.checkCancellation()
        do { try handle.write(contentsOf: data) }
        catch {
            let grown = PhysiologySelfWriteRegistry.FileGeneration.read(fd).map { $0.size - before.size }
            return .refused(errResult("The append failed: \(error.localizedDescription) "
                + (grown.map { "The file grew by \($0) of \(data.count) bytes." } ?? "How much of the text reached the file could not be read.")))
        }
        let after = PhysiologySelfWriteRegistry.FileGeneration.read(fd)
        var concurrent = ready.map { $0 != before } == true
            || after.map { $0.inode != before.inode || $0.mode != before.mode
                || $0.size - before.size != Int64(data.count) || (data.isEmpty && $0 != before) } == true
        var verifiedGeneration: PhysiologySelfWriteRegistry.FileGeneration?
        if !concurrent, ready != nil, let after, let expected,
           let actual = appendDigest(reader, length: after.size, stoppable: false) {
            concurrent = actual != expected
            if data.isEmpty || after.changedWithContent { verifiedGeneration = after }
        }
        unsettledNewFile = false
        let seen = PhysiologySelfWriteRegistry.shared.confirm(verifiedGeneration, at: resolved, mutation: mutation.id, concurrent: concurrent)
        return .written(seen, nil)
    }

    private static func replaceFile(_ data: Data, at resolved: URL, under verified: VerifiedPath.Parent,
                                    _ ctx: ConnectorActionContext, expectedHash: String?) throws -> WriteOutcome {
        var beforeContent: String?
        var existingMetadata = stat()
        let existingMode: mode_t?
        if unsafe fstatat(verified.fd, verified.name, &existingMetadata, AT_SYMLINK_NOFOLLOW) == 0 {
            guard existingMetadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                return .refused(errResult("Overwrite requires a regular file.", code: "path_not_allowed"))
            }
            existingMode = existingMetadata.st_mode & 0o777
        } else if errno == ENOENT {
            existingMode = nil
        } else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        if let fd = try? VerifiedPath.openFinal(verified, flags: O_RDONLY | O_NONBLOCK) {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var metadata = stat()
            if unsafe fstat(fd, &metadata) == 0,
               metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
               metadata.st_size <= 200_000,
               let before = try? handle.read(upToCount: 200_000) {
                beforeContent = String(data: before, encoding: .utf8)
            }
            try? handle.close()
        }
        let tmpName = "\(resolved.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString.prefix(8)).tmp"
        try Task.checkCancellation()
        let tmpFD = unsafe openat(
            verified.fd, tmpName,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            existingMode == nil ? 0o666 : 0o600)
        guard tmpFD >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = unsafe unlinkat(verified.fd, tmpName, 0) }
        let tmpHandle = FileHandle(fileDescriptor: tmpFD, closeOnDealloc: true)
        defer { try? tmpHandle.close() }
        try tmpHandle.write(contentsOf: data)
        if let existingMode, fchmod(tmpFD, existingMode) != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let expected = PhysiologySelfWriteRegistry.FileGeneration.read(tmpFD)
        try tmpHandle.close()
        try Task.checkCancellation()
        if let expectedHash, let failure = try replacementRefusal(verified, at: resolved, expectedHash: expectedHash) { return .refused(failure) }
        if let refusal = mutationRefusal(resolved, ctx) { return .refused(refusal) }
        let mutation = PhysiologySelfWriteRegistry.shared.beginMutation(at: [resolved], echo: echo(ctx))
        defer { mutation.release() }
        try Task.checkCancellation()
        if unsafe renameat(verified.fd, tmpName, verified.fd, verified.name) != 0 {
            let err = unsafe String(cString: strerror(errno))
            return .refused(errResult("atomic write failed: \(err)"))
        }
        let seen = PhysiologySelfWriteRegistry.shared.confirm(expected?.afterRename(to: verified), at: resolved, mutation: mutation.id)
        return .written(seen, beforeContent)
    }

    private static func replacementRefusal(_ verified: VerifiedPath.Parent, at resolved: URL, expectedHash: String) throws -> JSONValue? {
        do {
            let currentFD = try VerifiedPath.openFinal(verified, flags: O_RDONLY | O_NONBLOCK)
            let current = FileHandle(fileDescriptor: currentFD, closeOnDealloc: true)
            defer { try? current.close() }
            var digest = SHA256(), offset = 0, totalBytes = 0, version = ""
            repeat {
                try Task.checkCancellation()
                let window = try readFileWindow(handle: current, path: resolved,
                    maxBytes: connectorReadFileDefaultMaxBytes,
                    offset: offset, expectedVersion: version, preserveInvalidUTF8: true)
                guard !window.data.isEmpty || window.totalBytes == 0 else {
                    throw FileReadFailure(message: "Could not hash the complete original file.", code: "file_changed")
                }
                digest.update(data: window.data)
                offset += window.data.count
                totalBytes = window.totalBytes
                version = window.version
            } while offset < totalBytes
            var opened = stat(), named = stat()
            guard SHA256Hex.encode(digest.finalize()) == expectedHash,
                  unsafe fstat(currentFD, &opened) == 0,
                  unsafe fstatat(verified.fd, verified.name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  opened.st_dev == named.st_dev, opened.st_ino == named.st_ino else {
                return errResult("""
                    The file does not match expected_content_sha256 (use the content_sha256 from a whole-file read, not version). Read it \
                    again before revising; nothing was written.
                    """, code: "file_changed")
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return errResult("The original file could not be verified. Read it again before revising; nothing was written.", code: "file_changed")
        }
        return nil
    }
}
