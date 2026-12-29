import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import Darwin
import Synchronization
// Blueprint: | `FileSystemActions+DirectoryInventory.swift` | Descriptor-relative directory reads and turn-held ordered listings, including filtered home searches |
extension FileSystemActions {
    static func fileInfo(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        let rawPath = input["path"]?.stringValue ?? ""
        if rawPath.isEmpty { return errResult("path is required", code: "bad_input") }
        let resolved = resolvePath(rawPath, repoRoot: ctx.repoRoot, workspaceRoot: ctx.workspaceRoot, followFinalLink: false)
        let allowed = allowedRoots(ctx)
        if !allowed.isEmpty && !isWithinRoots(resolved, allowed) {
            return errResult("Path '\(resolved.path)' is outside sandbox roots: \(rootsRepr(allowed))", code: "path_not_allowed")
        }
        if isSensitiveDataPath(resolved, ctx) {
            return errResult("Path '\(resolved.path)' is under a sensitive data sub-tree.", code: "path_not_allowed")
        }
        do {
            var metadata = stat()
            if resolved.path == "/" {
                let fd = try VerifiedPath.open(resolved, flags: O_RDONLY | O_DIRECTORY)
                defer { _ = Darwin.close(fd) }
                guard unsafe fstat(fd, &metadata) == 0 else { throw VerifiedPath.Failure.posix(errno) }
            } else {
                let parent = try VerifiedPath.openParent(of: resolved)
                defer { parent.release() }
                guard unsafe fstatat(parent.fd, parent.name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                    let code = errno
                    throw code == ENOENT ? VerifiedPath.Failure.notFound : VerifiedPath.Failure.posix(code)
                }
            }
            let type = metadata.st_mode & mode_t(S_IFMT)
            let modified = Date(timeIntervalSince1970: Double(metadata.st_mtimespec.tv_sec) + Double(metadata.st_mtimespec.tv_nsec) / 1e9)
            return told(FileEntry(resolved, isDirectory: type == mode_t(S_IFDIR), sizeBytes: metadata.st_size,
                modifiedAt: NativeTimestampFormat.plainZulu(modified), regular: type == mode_t(S_IFREG)))
        } catch let failure as VerifiedPath.Failure { return errResult(failure.message, code: failure.code, path: resolved) }
        catch { return errResult(error.localizedDescription, code: "read_failed") }
    }
    static func listDir(_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        let started = ContinuousClock.now
        let request: DirectoryListingRequest
        switch admitDirectoryListing(input, ctx, started: started) {
        case .admitted(let admitted): request = admitted
        case .refused(let refusal): return refusal
        }
        do { return try directoryListing(request, ctx) }
        catch { return errResult(error.message, code: error.code, path: request.resolved) }
    }

    static func walkDirectory<Value>(_ folder: URL, visit: (Int32, String, UInt8) -> Bool,
        finish: (Int32, stat) -> Value) throws(FileReadFailure) -> Value {
        try scan(openDirectory(folder), device: nil, visit: { fd, name, type, _ in visit(fd, name, type) }, finish: finish)
    }

    private static func openDirectory(_ folder: URL) throws(FileReadFailure) -> Int32 {
        if Task.isCancelled { throw stoppedSearch }
        do { return try VerifiedPath.open(folder, flags: O_RDONLY | O_DIRECTORY) }
        catch let failure as VerifiedPath.Failure { throw FileReadFailure(message: failure.message, code: failure.code) }
        catch { throw FileReadFailure(message: error.localizedDescription, code: "read_failed") }
    }

    private static func scan<Value>(_ fd: Int32, device: dev_t?, visit: (Int32, String, UInt8, dev_t) -> Bool,
        finish: (Int32, stat) -> Value) throws(FileReadFailure) -> Value {
        guard let directory = unsafe fdopendir(fd) else {
            let code = errno
            close(fd)
            throw FileReadFailure(message: unsafe String(cString: strerror(code)), code: "read_failed")
        }
        defer { unsafe closedir(directory) }
        var before = stat()
        guard unsafe fstat(fd, &before) == 0 else {
            throw FileReadFailure(message: unsafe String(cString: strerror(errno)), code: "read_failed")
        }
        if let device, before.st_dev != device {
            throw FileReadFailure(message: "I left another volume out of this search.", code: "other_volume")
        }
        while true {
            if Task.isCancelled { throw stoppedSearch }
            errno = 0
            guard let pointer = unsafe readdir(directory) else {
                guard errno == 0 else { throw FileReadFailure(message: unsafe String(cString: strerror(errno)), code: "read_failed") }
                break
            }
            let name = unsafe withUnsafePointer(to: &pointer.pointee.d_name) { tuplePointer in
                unsafe tuplePointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { unsafe String(validatingCString: $0) }
            }
            guard let name else { throw FileReadFailure(message: "I couldn't read a file name as UTF-8.", code: "read_failed") }
            guard name != ".", name != ".." else { continue }
            if !visit(fd, name, unsafe pointer.pointee.d_type, before.st_dev) { break }
        }
        return finish(fd, before)
    }

    static let stoppedSearch = FileReadFailure(message: "I stopped reading the folder.", code: "cancelled")

    package static let recursiveListingRule = "Search a tree including ~, except /. Give name_contains or pictures:true. No size sort."

    fileprivate struct DirectoryListingRequest: Sendable {
        let resolved: URL
        let maxEntries: Int
        let after: String
        let nameContains: String
        let sort: String
        let budget: Int
        let deadline: ContinuousClock.Instant
        let caseSensitive: Bool
        let recursive: Bool
        let pictures: Bool
        let needle: String?
        let locale = Locale(identifier: "en_US_POSIX")

        func matches(_ name: String, type: UInt8) -> Bool {
            if pictures {
                let bytes = name.utf8
                guard type == UInt8(DT_REG), let dot = bytes.lastIndex(of: 46), dot != bytes.startIndex else { return false }
                let ext = String(decoding: bytes[bytes.index(after: dot)...], as: UTF8.self)
                guard VerifiedImageRead.imageMIME(forExtension: ext) != nil else { return false }
            }
            if nameContains.isEmpty { return true }
            if let needle, name.utf8.allSatisfy({ $0 < 128 }) {
                return (caseSensitive ? name : name.lowercased()).contains(needle)
            }
            return name.range(of: nameContains, options: caseSensitive ? [.literal] : [.literal, .caseInsensitive], locale: locale) != nil
        }

        func sameSearch(_ other: Self) -> Bool {
            resolved.path.utf8.elementsEqual(other.resolved.path.utf8) && nameContains.utf8.elementsEqual(other.nameContains.utf8)
                && caseSensitive == other.caseSensitive && sort == other.sort && recursive == other.recursive && pictures == other.pictures
        }
    }

    fileprivate struct Listing: Sendable {
        var matches: [Entry] = []
        var visible = 0
        var gaps: [String] = []
        let observed = NativeTimestampFormat.plainZulu(Date())
    }

    package final class Listings: TurnPart, Sendable {
        package static let unset: Listings? = nil
        package let turnID: String
        package typealias Reader = @Sendable (Turn, String) -> Bool
        package let bind: @Sendable (Turn, String) -> Reader?
        fileprivate struct Held: Sendable {
            let request: DirectoryListingRequest
            let listing: Listing
            let access: [String: JSONValue]
            let reader: Reader
            var pictures: PictureSheet?
        }
        fileprivate let held = Mutex<[String: Held]?>([:])

        package init<Scope: Sendable & Equatable>(_ id: String, reader: @escaping @Sendable (Turn, String) -> Scope?) {
            turnID = id
            bind = { turn, surface in
                guard let scope = reader(turn, surface) else { return nil }
                let part = turn.partID, preview = turn.doorPreview != nil
                return { @Sendable next, surface in
                    next.partID == part && (next.doorPreview != nil) == preview && reader(next, surface) == scope
                }
            }
        }

        func listing(of members: [PictureSheet.Member], turn: Turn, surface: String) -> String? {
            guard turn.id == turnID, !members.isEmpty, members.allSatisfy({ $0.original != nil }) else { return nil }
            let selected = Set(members.map { Data($0.path.utf8) })
            var match: String?
            for (key, source) in held.withLock({ $0 ?? [:] }) where source.request.pictures && source.listing.matches.count > members.count {
                let root = source.request.resolved
                guard source.reader(turn, surface) else { continue }
                var left = selected
                for entry in source.listing.matches {
                    if Task.isCancelled { return nil }
                    left.remove(Data(root.appendingPathComponent(entry.name, isDirectory: false).path.utf8))
                    if left.isEmpty { break }
                }
                guard left.isEmpty else { continue }
                guard match == nil else { return nil }
                match = "\(source.listing.matches.count) listed \(Original.prefix)\(key)"
            }
            return match
        }

        @concurrent package func pictures(_ path: String, turn: Turn, surface: String) async throws -> PictureSheet? {
            let key = String(path.dropFirst(Original.prefix.count))
            guard turnID == turn.id, path.hasPrefix(Original.prefix), let source = held.withLock({ $0?[key] }),
                  source.request.pictures, source.reader(turn, surface) else { return nil }
            if let sheet = source.pictures { return sheet }
            let paths = source.listing.matches.map { source.request.resolved.appendingPathComponent($0.name, isDirectory: false).path }
            let members = try await PictureSheet.hold(paths) { name in
                let file = URL(fileURLWithPath: name, isDirectory: false)
                guard !connectorPathIsSensitiveData(file, dataRoot: turn.dataRoot, turn: turn) else {
                    throw FileReadFailure(message: FileSystemActions.sensitiveReadRefusal(file), code: "path_not_allowed")
                }
                return file
            }
            let sheet = PictureSheet(address: path, members: members, source: "listing", listing: nil, days: PictureSheet.days(of: members), end: 0, map: nil)
            return held.withLock { values in
                if let existing = values?[key]?.pictures { return existing }
                values?[key]?.pictures = sheet
                return values?[key]?.pictures
            }
        }

        package func close() { held.withLock { $0 = nil } }
    }

    private enum DirectoryListingAdmission {
        case admitted(DirectoryListingRequest)
        case refused(JSONValue)
    }

    private static func admitDirectoryListing(_ input: [String: JSONValue], _ ctx: ConnectorActionContext,
        started: ContinuousClock.Instant) -> DirectoryListingAdmission {
        let rawPath = input["path"]?.stringValue ?? ""
        if rawPath.isEmpty { return .refused(errResult("path is required", code: "bad_input")) }
        let rawMe = input["max_entries"]
        guard let askedEntries = safeInt(rawMe, default: connectorListDirMaxEntries) else {
            return .refused(errResult("max_entries must be an integer, got \(jsonRepr(rawMe))", code: "bad_input"))
        }
        let reach = ctx.turn?.reach ?? .mind, given = (rawMe ?? .null) == .null ? nil : askedEntries
        let maxEntries = min(reach.rows(given, usual: connectorListDirMaxEntries, most: connectorListDirMaxEntries), max(1, reach.room / 512))
        for field in ["name_contains", "after", "sort"] {
            switch input[field] {
            case nil, .null?, .string?: break
            default: return .refused(errResult("\(field) must be a string", code: "bad_input"))
            }
        }
        let nameContains = input["name_contains"]?.stringValue ?? ""
        let sort = (input["sort"]?.stringValue ?? "").isEmpty ? "name" : (input["sort"]?.stringValue ?? "")
        guard ["name", "newest", "added", "size"].contains(sort) else { return .refused(errResult("sort must be name, newest, added or size", code: "bad_input")) }
        guard let budget = safeInt(input["time_budget_seconds"], default: 5), (1...20).contains(budget) else {
            return .refused(errResult("time_budget_seconds must be an integer from 1 to 20", code: "bad_input"))
        }
        let deadline = started.advanced(by: .seconds(budget))
        let after = input["after"]?.stringValue ?? ""
        if sort == "size" && !after.isEmpty { return .refused(errResult("Size scans cannot page.", code: "bad_input")) }
        let caseSensitive: Bool
        switch input["case_sensitive"] {
        case .bool(let value)?: caseSensitive = value
        case nil, .null?: caseSensitive = false
        default: return .refused(errResult("case_sensitive must be a boolean", code: "bad_input"))
        }
        let resolved = resolvePath(rawPath, repoRoot: ctx.repoRoot, workspaceRoot: ctx.workspaceRoot)
        let recursive = input["recursive"] == .bool(true)
        let pictures = input["pictures"] == .bool(true)
        if recursive && (nameContains.isEmpty && !pictures || sort == "size" || resolved.path == "/") {
            return .refused(errResult(recursiveListingRule, code: "bad_input"))
        }
        let allowed = allowedRoots(ctx)
        if !allowed.isEmpty && !isWithinRoots(resolved, allowed) {
            return .refused(errResult(
                "Path '\(resolved.path)' is outside sandbox roots: \(rootsRepr(allowed))",
                code: "path_not_allowed"
            ))
        }
        if isSensitiveDataPath(resolved, ctx) {
            return .refused(errResult(
                "Path '\(resolved.path)' is under a sensitive data sub-tree (OAuth tokens, "
                + "pairing secrets, provider credentials, trust policy). "
                + "Use the app's own actions for this data instead.",
                code: "path_not_allowed"
            ))
        }
        do {
            guard let isDirectory = try readPathIsDirectory(resolved) else {
                return .refused(errResult("Directory not found: \(resolved.path)", code: "file_not_found", path: resolved, pathKind: "missing"))
            }
            if !isDirectory { return .refused(errResult("Not a directory: \(resolved.path)", code: "wrong_path_kind", path: resolved, pathKind: "file")) }
        } catch let failure as FileReadFailure { return .refused(errResult(failure.message, code: failure.code, path: resolved)) }
        catch { return .refused(errResult(error.localizedDescription, code: "read_failed", path: resolved)) }
        return .admitted(DirectoryListingRequest(resolved: resolved, maxEntries: maxEntries, after: after,
            nameContains: nameContains, sort: sort, budget: budget, deadline: deadline, caseSensitive: caseSensitive, recursive: recursive,
            pictures: pictures, needle: nameContains.utf8.allSatisfy { $0 < 128 } ? (caseSensitive ? nameContains : nameContains.lowercased()) : nil))
    }

    fileprivate struct Entry: Sendable {
        var name: String
        let type: UInt8
        var isFile: Bool { type != UInt8(DT_DIR) }
        var modified, added, created: Date?
        var bytes: Int64 = 0
        var complete = false
        var length: Int64?

        func precedes(_ other: Self, sort: String) -> Bool {
            if sort == "size", bytes != other.bytes { return bytes > other.bytes }
            if sort == "newest" || sort == "added" {
                let left = sort == "newest" ? created : added
                let right = sort == "newest" ? other.created : other.added
                if let left, let right {
                    if left != right { return left > right }
                } else if left != right { return left != nil }
            }
            if isFile != other.isFile { return !isFile }
            return name < other.name
        }
    }

    private static func entry(_ fd: Int32, _ name: String, _ type: UInt8, sort: String) -> Entry {
        var entry = Entry(name: name, type: type)
        if sort != "size", type == UInt8(DT_REG) || (["newest", "added"].contains(sort) && type == UInt8(DT_DIR)) {
            var attrs = attrlist()
            attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            attrs.commonattr = UInt32(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_ADDEDTIME)
            let isRegular = type == UInt8(DT_REG)
            if isRegular { attrs.fileattr = UInt32(ATTR_FILE_DATALENGTH) }
            var bytes = [UInt8](repeating: 0, count: 4 + 3 * MemoryLayout<timespec>.size + MemoryLayout<off_t>.size)
            let status = bytes.withUnsafeMutableBytes {
                unsafe getattrlistat(fd, name, &attrs, $0.baseAddress, $0.count, UInt(FSOPT_NOFOLLOW))
            }
            if status == 0 {
                bytes.withUnsafeBytes {
                    let stride = MemoryLayout<timespec>.size
                    let created = unsafe $0.loadUnaligned(fromByteOffset: 4, as: timespec.self)
                    let modified = unsafe $0.loadUnaligned(fromByteOffset: 4 + stride, as: timespec.self)
                    let added = unsafe $0.loadUnaligned(fromByteOffset: 4 + 2 * stride, as: timespec.self)
                    if created.tv_sec != 0 || created.tv_nsec != 0 { entry.created = Date(timeIntervalSince1970: Double(created.tv_sec) + Double(created.tv_nsec) / 1e9) }
                    entry.modified = Date(timeIntervalSince1970: Double(modified.tv_sec) + Double(modified.tv_nsec) / 1e9)
                    if added.tv_sec > 0 { entry.added = Date(timeIntervalSince1970: Double(added.tv_sec) + Double(added.tv_nsec) / 1e9) }
                    if isRegular {
                        entry.length = Int64(unsafe $0.loadUnaligned(fromByteOffset: 4 + 3 * stride, as: off_t.self))
                    }
                }
            }
        }
        return entry
    }

    private static func entryType(_ parent: Int32, _ name: String, _ hint: UInt8) -> UInt8? {
        guard hint == UInt8(DT_UNKNOWN) else { return hint }
        var info = stat()
        guard unsafe fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return UInt8(DT_DIR)
        case S_IFREG: return UInt8(DT_REG)
        case S_IFLNK: return UInt8(DT_LNK)
        default: return hint
        }
    }

    private struct TreeFound: Sendable {
        var matches: [Entry] = []
        var visible = 0
        var gaps: [String] = []
        var folders: [String] = []

        mutating func take(_ other: Self) {
            matches += other.matches
            visible += other.visible
            gaps += other.gaps
            folders += other.folders
        }
    }

    private final class TreeLevel: Sendable {
        private struct State { var next = 0, stopped = false, found = TreeFound() }
        private static let share = 16, hands = 6
        let folders: [String]
        private let state = Mutex(State())

        init(_ folders: [String]) { self.folders = folders }

        func read(_ folder: @escaping @Sendable (String, inout TreeFound) -> Void) -> TreeFound? {
            let shares = (folders.count + Self.share - 1) / Self.share
            DispatchQueue.concurrentPerform(iterations: min(Self.hands, shares)) { _ in
                var found = TreeFound()
                while let batch = self.batch() {
                    for path in self.folders[batch] { folder(path, &found) }
                }
                self.state.withLock { $0.found.take(found) }
            }
            return state.withLock { $0.stopped ? nil : $0.found }
        }

        private func batch() -> Range<Int>? {
            state.withLock { state in
                if Task.isCancelled { state.stopped = true }
                guard !state.stopped, state.next < folders.count else { return nil }
                let start = state.next
                state.next = min(folders.count, start + Self.share)
                return start..<state.next
            }
        }
    }

    private static func openFolder(_ path: String, under base: Int32) -> Int32 {
        var at = base, rest = path[...]
        while true {
            var head = rest
            while head.utf8.count >= Int(PATH_MAX), let cut = head.lastIndex(of: "/") { head = head[..<cut] }
            let next = unsafe openat(at, String(head), O_RDONLY | O_NOFOLLOW_ANY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK)
            if at != base { close(at) }
            guard next >= 0, head.endIndex != rest.endIndex else { return next }
            at = next
            rest = rest[rest.index(after: head.endIndex)...]
        }
    }

    private static func tree(_ request: DirectoryListingRequest, _ ctx: ConnectorActionContext) throws(FileReadFailure) -> Listing {
        let root = request.resolved.path
        let own = (ctx.dataRoot ?? PersistenceCore.defaultDataRoot()).standardizedFileURL.resolvingSymlinksInPath()
        let data = own.path.lowercased(), part = ctx.appDataWrite != nil
        let apart = [InstallPaths.current.home.resolvingSymlinksInPath().appendingPathComponent(".Trash").path,
                     own.appendingPathComponent("tool_results").path]
        @Sendable func read(_ fd: Int32, _ prefix: String, device: dev_t?, into found: inout TreeFound) throws(FileReadFailure) -> dev_t {
            try scan(fd, device: device) { parent, name, hint, _ in
                found.visible += 1
                if hint == UInt8(DT_UNKNOWN), sensitiveEntry(root + "/" + prefix + name, under: data, part: part) { return true }
                guard let type = entryType(parent, name, hint) else {
                    found.gaps.append(root + "/" + prefix + name)
                    return true
                }
                let directory = type == UInt8(DT_DIR)
                let matches = request.matches(name, type: type)
                guard directory || matches else { return true }
                let relative = prefix + name, path = root + "/" + relative
                guard !sensitiveEntry(path, under: data, part: part) else { return true }
                if type == UInt8(DT_LNK), isSensitiveDataPath(URL(fileURLWithPath: path), ctx) { return true }
                if matches {
                    var match = entry(parent, name, type, sort: request.sort)
                    if (type == UInt8(DT_REG) || directory && request.sort != "name") && match.modified == nil { found.gaps.append(path) }
                    match.name = relative
                    found.matches.append(match)
                }
                if directory, !apart.contains(path) { found.folders.append(relative) }
                return true
            } finish: { _, before in before.st_dev }
        }
        let base = try openDirectory(request.resolved)
        defer { close(base) }
        var level = TreeFound()
        var listing = Listing()
        let fd = openFolder(".", under: base)
        guard fd >= 0 else { throw FileReadFailure(message: unsafe String(cString: strerror(errno)), code: "read_failed") }
        let device = try read(fd, "", device: nil, into: &level)
        while true {
            listing.matches += level.matches
            listing.visible += level.visible
            listing.gaps += level.gaps
            guard !level.folders.isEmpty else { break }
            let next = TreeLevel(level.folders).read { path, found in
                let fd = openFolder(path, under: base)
                guard fd >= 0 else { found.gaps.append(root + "/" + path); return }
                do { _ = try read(fd, path + "/", device: device, into: &found) }
                catch { found.gaps.append(root + "/" + path) }
            }
            guard let next else { throw stoppedSearch }
            level = next
        }
        listing.gaps.sort()
        return listing
    }

    private static func directoryListing(_ request: DirectoryListingRequest, _ ctx: ConnectorActionContext) throws(FileReadFailure) -> JSONValue {
        let store = ctx.turn?[Listings.self]
        if !request.after.isEmpty {
            let parts = request.after.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let start = Int(parts[1]), start > 0, let turn = ctx.turn,
                  let held = store?.held.withLock({ $0?[String(parts[0])] }), held.request.sameSearch(request),
                  start < held.listing.matches.count, held.access == ctx.fileAccess, held.reader(turn, ctx.surface) else {
                throw FileReadFailure(message: "I no longer have that place for this search. Omit after for a fresh list.", code: "continuation_unavailable")
            }
            _ = Darwin.close(try openDirectory(request.resolved))
            return receipt(held.listing, request, start: start, key: String(parts[0]))
        }

        let reader: Listings.Reader? = request.sort == "size" ? nil : ctx.turn.flatMap { store?.bind($0, ctx.surface) }
        var listing = try request.recursive ? tree(request, ctx) : Listing()
        if !request.recursive {
            let bySize = request.sort == "size"
            var namesComplete = true
            let sizeResult = try walkDirectory(request.resolved) { fd, name, hint in
                if bySize && ContinuousClock.now >= request.deadline { namesComplete = false; return false }
                listing.visible += 1
                let known = entryType(fd, name, hint), type = known ?? hint
                if known == nil { listing.gaps.append(request.resolved.appendingPathComponent(name).path) }
                if bySize || request.matches(name, type: type) { listing.matches.append(entry(fd, name, type, sort: request.sort)) }
                return true
            } finish: { fd, before -> JSONValue? in
                guard bySize else { return nil }
                var seen: Set<UInt64> = []
                var allocated = Int64(before.st_blocks) * 512
                for index in listing.matches.indices {
                    let name = listing.matches[index].name, path = request.resolved.appendingPathComponent(name)
                    let size = allocatedSize(parent: fd, name: name, path: path, device: before.st_dev,
                        deadline: request.deadline, context: ctx, seen: &seen)
                    listing.matches[index].bytes = size.bytes
                    listing.matches[index].complete = size.complete
                    allocated += size.bytes
                    if !size.complete { listing.gaps.append(path.path) }
                }
                var after = stat()
                if !namesComplete || (unsafe fstat(fd, &after)) != 0 || before.st_mtimespec.tv_sec != after.st_mtimespec.tv_sec
                    || before.st_mtimespec.tv_nsec != after.st_mtimespec.tv_nsec { listing.gaps.append(request.resolved.path) }
                listing.matches.removeAll { !request.matches($0.name, type: $0.type) }
                listing.matches.sort { $0.precedes($1, sort: request.sort) }
                return receipt(listing, request, allocated: allocated, namesComplete: namesComplete)
            }
            if let sizeResult { return sizeResult }
        }
        try order(&listing, sort: request.sort)
        var key: String?
        if request.pictures || listing.matches.count > request.maxEntries, let reader, let store, ctx.turn?.id == store.turnID {
            let id = UUID().uuidString
            let held = Listings.Held(request: request, listing: listing, access: ctx.fileAccess, reader: reader)
            key = store.held.withLock { values in
                guard values != nil else { return nil }
                values?[id] = held
                return id
            }
        }
        return receipt(listing, request, key: key)
    }

    private static func order(_ listing: inout Listing, sort: String) throws(FileReadFailure) {
        do {
            try listing.matches.sort {
                if Task.isCancelled { throw stoppedSearch }
                return $0.precedes($1, sort: sort)
            }
        } catch { throw stoppedSearch }
    }

    private static func receipt(_ listing: Listing, _ request: DirectoryListingRequest, start: Int = 0, key: String? = nil,
                                allocated: Int64? = nil, namesComplete: Bool = true) -> JSONValue {
        let bySize = allocated != nil, matches = listing.matches, resolved = request.resolved
        let page = matches.dropFirst(start).prefix(request.maxEntries)
        let offset = start + page.count
        let more = offset < matches.count || !namesComplete
        var next: JSONValue?
        if more, let key {
            var args: [String: JSONValue] = [
                "path": .string(resolved.path), "name_contains": .string(request.nameContains), "sort": .string(request.sort),
                "case_sensitive": .bool(request.caseSensitive), "max_entries": .int(Int64(request.maxEntries)), "after": .string("\(key)/\(offset)")
            ]
            if request.recursive { args["recursive"] = .bool(true) }
            if request.pictures { args["pictures"] = .bool(true) }
            next = .object(args)
        }
        var coverage = request.recursive ? "Tree including hidden names. No link or volume traversal. Private paths excluded. The Trash and my own tool results only when path is in them." : "Children including hidden names."
        if request.pictures { coverage += " Picture extensions." }
        switch request.sort {
        case "size":
            coverage += " Allocated bytes, hard links once. No links or other volumes traversed. Incomplete sizes are lower bounds."
        case "newest": coverage += " By file creation, unknown last."
        case "added": coverage += " By added_at, unknown last."
        default: break
        }
        if more && !bySize && next == nil { coverage += " I couldn't hold a place for another page." }
        let entries: [FileEntry] = page.map { item in
            FileEntry(resolved.appendingPathComponent(item.name, isDirectory: !item.isFile), isDirectory: !item.isFile, sizeBytes: item.length,
                modifiedAt: item.modified.map { NativeTimestampFormat.plainZulu($0) }, addedAt: item.added.map { NativeTimestampFormat.plainZulu($0) },
                createdAt: request.sort == "newest" ? item.created.map { NativeTimestampFormat.plainZulu($0) } : nil,
                allocatedBytes: bySize ? item.bytes : nil, sizeComplete: bySize ? item.complete : nil)
        }
        let complete = listing.gaps.isEmpty
        return told(FolderListing(entries: entries, path: resolved.path, count: page.count,
            sheet: request.pictures && !matches.isEmpty ? key.map { Original.prefix + $0 } : nil, totalMatching: matches.count, totalVisible: listing.visible,
            observedAt: key != nil || request.recursive ? listing.observed : nil,
            hasMore: more, truncated: more, next: next, sort: request.sort, nameContains: request.nameContains, caseSensitive: request.caseSensitive,
            offset: start, coverage: coverage, allocatedBytes: allocated, sizeComplete: bySize ? complete : nil,
            listingComplete: bySize ? namesComplete : request.recursive ? complete : nil, partialPaths: bySize || !complete ? listing.gaps : nil,
            timeBudgetSeconds: bySize ? request.budget : nil), status: complete ? "completed" : "partial")
    }
    static func allocatedSize(parent: Int32, name: String, path: URL, device: dev_t,
                              deadline: ContinuousClock.Instant, context: ConnectorActionContext,
                              seen: inout Set<UInt64>) -> (bytes: Int64, complete: Bool) {
        guard ContinuousClock.now < deadline, !isSensitiveDataPath(path, context) else { return (0, false) }
        var info = stat()
        guard unsafe fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == device else { return (0, false) }
        let directory = (info.st_mode & S_IFMT) == S_IFDIR
        if !directory && info.st_nlink > 1 && !seen.insert(UInt64(info.st_ino)).inserted { return (0, true) }
        var bytes = Int64(info.st_blocks) * 512
        guard directory else { return (bytes, true) }
        let fd = unsafe openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return (bytes, false) }
        guard let stream = unsafe fdopendir(fd) else { close(fd); return (bytes, false) }
        defer { unsafe closedir(stream) }
        var opened = stat()
        guard unsafe fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else { return (bytes, false) }
        var complete = true
        while ContinuousClock.now < deadline {
            errno = 0
            guard let pointer = unsafe readdir(stream) else {
                var after = stat()
                return (bytes, complete && errno == 0 && (unsafe fstat(fd, &after)) == 0
                    && opened.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
                    && opened.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec)
            }
            var raw = unsafe pointer.pointee.d_name
            let child = withUnsafePointer(to: &raw) {
                unsafe $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { unsafe String(cString: $0) }
            }
            guard child != ".", child != ".." else { continue }
            let size = allocatedSize(parent: fd, name: child, path: path.appendingPathComponent(child),
                device: device, deadline: deadline, context: context, seen: &seen)
            bytes += size.bytes
            complete = complete && size.complete
        }
        return (bytes, false)
    }
}
