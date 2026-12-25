import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `FileSystemActions+FolderSearch.swift` | One ordered inventory per folder search, reconciled on membership changes, with the child's own next held at the first omitted record |
extension FileSystemActions {
    struct FolderInventory: Sendable {
        var names: [String]
        var generation: PhysiologySelfWriteRegistry.FileGeneration
        let device: dev_t
        var failures: [Data: FileReadFailure]
        var vanished = 0
    }

    static func folderInventory(_ folder: URL, pattern: String, picturesOnly: Bool = false) throws(FileReadFailure) -> FolderInventory {
        var names: [String] = []
        var failures: [Data: FileReadFailure] = [:]
        let glob = pattern.precomposedStringWithCanonicalMapping
        return try walkDirectory(folder) { fd, name, type in
            guard type != UInt8(DT_DIR), !name.hasPrefix(".") || glob.hasPrefix("."),
                  glob == "*" || fnmatch(glob, name.precomposedStringWithCanonicalMapping, FNM_CASEFOLD) == 0 else { return true }
            if picturesOnly, VerifiedImageRead.imageMIME(forExtension: (name as NSString).pathExtension) == nil { return true }
            if type == UInt8(DT_UNKNOWN) || type == UInt8(DT_LNK) {
                var info = stat()
                if unsafe fstatat(fd, name, &info, 0) == 0 {
                    if info.st_mode & S_IFMT == S_IFDIR { return true }
                } else {
                    let code = errno
                    let broken = type == UInt8(DT_LNK) && code == ENOENT
                    let reason = broken ? "The link has no target." : unsafe String(cString: strerror(code))
                    failures[Data(name.utf8)] = FileReadFailure(message: reason, code: code == ENOENT ? "file_not_found" : "read_failed")
                }
            }
            names.append(name)
            return true
        } finish: { _, info in
            names.sort(by: precedes)
            return FolderInventory(names: names, generation: .from(info), device: info.st_dev, failures: failures)
        }
    }

    private static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        let order = lhs.localizedStandardCompare(rhs)
        return order == .orderedSame ? lhs.utf8.lexicographicallyPrecedes(rhs.utf8) : order == .orderedAscending
    }

    private struct FolderLine: Sendable {
        let name: String
        let line: FileReading.Line
    }

    private struct FolderSearch: Sendable {
        let folder: URL
        let pattern: String
        let query: String
        let picturesOnly: Bool
        let session: String?
        var inventory: FolderInventory
        var reading: MeaningSearch.Reading<FolderLine>
        var sources: [String: [String: JSONValue]] = [:]
        var index = 0
        var child: [String: JSONValue]?
        var left: Int { inventory.names.count - index }

        mutating func advance() {
            index += 1
            child = nil
        }

        mutating func reconcile(finishing: Bool = false) throws(FileReadFailure) {
            if Task.isCancelled { throw stoppedSearch }
            let info: stat
            do {
                guard let current = try VerifiedPath.entryMetadata(folder) else { throw VerifiedPath.Failure.notFound }
                info = current
            } catch let failure as VerifiedPath.Failure { throw FileReadFailure(message: failure.message, code: failure.code) }
            catch { throw FileReadFailure(message: error.localizedDescription, code: "read_failed") }
            let changed = FileReadFailure(message: "The folder changed while I searched it. Start a new search.", code: "directory_changed")
            guard info.st_dev == inventory.device, info.st_ino == inventory.generation.inode else { throw changed }
            guard PhysiologySelfWriteRegistry.FileGeneration.from(info) != inventory.generation else { return }
            guard !finishing else { throw changed }
            let fresh = try folderInventory(folder, pattern: pattern, picturesOnly: picturesOnly)
            guard fresh.device == inventory.device, fresh.generation.inode == inventory.generation.inode else { throw changed }
            var current = Set(fresh.names.map { Data($0.utf8) })
            inventory.failures = fresh.failures
            inventory.vanished = 0
            for (offset, name) in inventory.names.enumerated() {
                if Task.isCancelled { throw stoppedSearch }
                let key = Data(name.utf8)
                if current.remove(key) != nil { continue }
                inventory.vanished += 1
                if offset >= index {
                    inventory.failures[key] = FileReadFailure(message: "This name left the search.", code: "file_not_found")
                }
            }
            if !current.isEmpty {
                let first = index + (child == nil ? 0 : 1)
                inventory.names.append(contentsOf: fresh.names.filter { current.contains(Data($0.utf8)) })
                inventory.names[first...].sort(by: precedes)
            }
            inventory.generation = fresh.generation
        }
    }

    private final class SearchPage {
        let search: FolderSearch
        init(_ search: FolderSearch) { self.search = search }
    }

    private static let folderPages: Mutex<NSCache<NSString, SearchPage>> = {
        let pages = NSCache<NSString, SearchPage>()
        pages.countLimit = 64
        return Mutex(pages)
    }()

    private static func openSearch(_ folder: URL, pattern: String, query: String, session: String?,
        input: [String: JSONValue]) throws(FileReadFailure) -> FolderSearch {
        let after = input["after"]?.stringValue ?? ""
        let position = input["position"]?.stringValue ?? ""
        if after.isEmpty && !position.isEmpty {
            throw FileReadFailure(message: "Copy next unchanged to continue a folder search.", code: "bad_input")
        }
        let sheet = input["sheet"] == .bool(true)
        let picturesOnly = sheet && input["match"] == nil
        if after.contains("/") || sheet && !after.isEmpty {
            guard after.hasPrefix(sheet ? "sheet/" : "folder/"), var search = folderPages.withLock({ $0.object(forKey: after as NSString)?.search }),
                  search.folder.path.utf8.elementsEqual(folder.path.utf8), search.session == session, search.picturesOnly == picturesOnly,
                  search.pattern.utf8.elementsEqual(pattern.utf8), search.query.utf8.elementsEqual(query.utf8),
                  position.isEmpty else {
                throw FileReadFailure(message: "I don't have that place in this search. Start again without after.", code: "continuation_unavailable")
            }
            try search.reconcile()
            return search
        }
        var search = FolderSearch(folder: folder, pattern: pattern, query: query, picturesOnly: picturesOnly, session: session,
            inventory: try folderInventory(folder, pattern: pattern, picturesOnly: picturesOnly), reading: .init([query]))
        if !after.isEmpty {
            let names = search.inventory.names
            search.index = names.firstIndex(where: { precedes(after, $0) }) ?? names.count
            if !position.isEmpty {
                if search.index > 0, names[search.index - 1].utf8.elementsEqual(after.utf8) {
                    search.index -= 1
                    search.child = ["position": .string(position), "query": .string(query)]
                } else {
                    search.inventory.names.insert(after, at: search.index)
                    search.inventory.failures[Data(after.utf8)] = FileReadFailure(message: "This name left the search.", code: "file_not_found")
                }
            }
        }
        return search
    }

    private static func continuation(_ search: FolderSearch, sheet: Bool) -> JSONValue {
        let key = (sheet ? "sheet/" : "folder/") + UUID().uuidString
        folderPages.withLock { $0.setObject(SearchPage(search), forKey: key as NSString) }
        return .string(key)
    }

    static func picturePage(_ folder: URL, input: [String: JSONValue], session: String?, preview: Bool)
        throws(FileReadFailure) -> (paths: [String], matched: Int, next: JSONValue?) {
        var search = try openSearch(folder, pattern: input["match"]?.stringValue ?? "*", query: "", session: session, input: input)
        let names = search.inventory.names.dropFirst(search.index).prefix(Sight.onSheet)
        search.index += names.count
        var next: JSONValue?
        if search.left > 0, !preview {
            var args = input
            args["after"] = continuation(search, sheet: true)
            next = .object(args)
        }
        return (names.map { folder.appendingPathComponent($0, isDirectory: false).path }, search.inventory.names.count, next)
    }

    static func searchFolder(_ folder: URL, pattern: String, input: [String: JSONValue], _ ctx: ConnectorActionContext, reader: VisionKitTextRecognizer) async -> JSONValue {
        switch input["after"] {
        case nil, .null?, .string?: break
        default: return errResult("after must be a string", code: "bad_input")
        }
        let query = input["query"]?.stringValue ?? ""
        var search: FolderSearch
        do {
            search = try openSearch(folder, pattern: pattern, query: query, session: ctx.turn?.verifiedSessionID ?? ctx.turn?.session, input: input)
        } catch { return errResult(error.message, code: error.code, path: folder) }
        let reach = ctx.turn?.reach ?? .mind
        let requestedMax = excerptLines(input, reach)
        let recordLimit = reach.rows(nil, usual: connectorGrepMaxResults, most: connectorGrepMaxResults)
        let characterLimit = reach.isCode ? reach.room : connectorResultMaxChars
        var files: [FileReading.Member] = [], unread: [JSONValue] = []
        var records = 0, used = 0, searched = 0
        var checkedEnd = false
        while true {
            if Task.isCancelled { return errResult(stoppedSearch.message, code: stoppedSearch.code) }
            if search.left == 0 {
                do { try search.reconcile(finishing: checkedEnd) }
                catch {
                    if error.code == "cancelled" { return errResult(error.message, code: error.code) }
                    unread.append(.object(["path": .string(folder.path), "error_code": .string(error.code), "error": .string(error.message)]))
                }
                if search.left == 0 { break }
                checkedEnd = true
            }
            if records + unread.count >= recordLimit || used >= max(1, characterLimit) { break }
            let name = search.inventory.names[search.index]
            var single = search.child ?? ["query": .string(query)]
            single["path"] = .string(folder.appendingPathComponent(name, isDirectory: false).path)
            if single["max_lines"] == nil { single["max_lines"] = .int(Int64(min(requestedMax, recordLimit - records))) }
            let room = min(reach.bytes(excerptPageBytes), max(1, characterLimit - used))
            let result: JSONValue
            if !search.inventory.failures.isEmpty, let failure = search.inventory.failures[Data(name.utf8)] {
                result = errResult(failure.message, code: failure.code)
            } else {
                result = await fileExcerpt(single, ctx, pageBytes: room, reader: reader, within: folder) { lines in
                    search.reading.take(lines) { FolderLine(name: name, line: $0) }
                }
            }
            let fields = result.objectValue ?? [:]
            if fields["error_code"] == .string("cancelled") { return result }
            guard fields["ok"] == .bool(true) else {
                if fields["error_code"] == .string("excerpt_too_large"), used > 0 { break }
                unread.append(.object(["name": .string(name), "error_code": fields["error_code"] ?? .null, "error": fields["error"] ?? .null]))
                used += name.utf8.count + (fields["error"]?.stringValue?.utf8.count ?? 0) + 64
                search.advance()
                continue
            }
            let found = fields["records"]?.arrayValue ?? []
            let coverage = fields["coverage"]?.objectValue
            let more = fields["has_more"] == .bool(true)
            let next = fields["next"]?.objectValue
            let advances = more && next != nil && next != search.child
            let gap = coverage?["unread"] != nil || fields["redacted"] == .bool(true) || (more && !advances)
            if gap {
                unread.append(.object(["name": .string(name), "error_code": .string("incomplete_read"),
                    "version": fields["version"] ?? .null, "coverage": fields["coverage"] ?? .null]))
                used += 512
            }
            if found.isEmpty {
                if !search.reading.answered[0] { search.sources[name] = fields }
            } else {
                search.reading.settle()
                search.sources = [:]
                records += found.count
                files.append(.init(name: name, result: result))
                do { used += try result.serialize(pretty: false).utf8.count + name.utf8.count + 32 }
                catch { return errResult(error.localizedDescription, code: "answer_unwritten") }
            }
            if advances {
                search.child = next
                if !found.isEmpty || gap { searched += 1; break }
                continue
            }
            searched += 1
            search.advance()
        }
        var reading = FileReading(folder)
        reading.match = pattern
        reading.query = query
        reading.matched = search.inventory.names.count
        if search.inventory.vanished > 0 {
            reading.coverage = .object(["vanished": .int(Int64(search.inventory.vanished))])
        }
        reading.searched = searched
        reading.matchingLines = records
        if search.left == 0, !search.reading.answered[0] {
            do {
                let near = try await nearest(search.reading, ctx.readOptions.search, room: max(1, characterLimit - used)) { $0.line.text }
                var names: [String] = []
                for place in near.places where !names.contains(place.name) { names.append(place.name) }
                for name in names {
                    var file = FileReading(folder.appendingPathComponent(name, isDirectory: false))
                    file.nearest = near.places.filter { $0.name == name }.map(\.line)
                    var source = search.sources[name] ?? [:]
                    source["nearest"] = file.read.objectValue?["nearest"]
                    files.append(.init(name: name, result: .object(source)))
                }
                reading.note = near.note
            } catch { return errResult(stoppedSearch.message, code: stoppedSearch.code) }
        }
        reading.files = files
        reading.unread = unread
        reading.hasMore = search.left > 0
        if search.left > 0 {
            reading.filesLeft = search.left
            var next: [String: JSONValue] = ["after": continuation(search, sheet: false), "path": .string(folder.path), "match": .string(pattern), "query": .string(query)]
            next["max_lines"] = input["max_lines"]
            reading.next = .object(next)
        }
        return told(reading, status: search.left > 0 || !unread.isEmpty ? "partial" : "ok", ["ok": .bool(true)])
    }
}
