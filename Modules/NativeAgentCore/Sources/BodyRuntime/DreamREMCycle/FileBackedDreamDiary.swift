import NativeAgentShared
import Foundation
import Synchronization
import Darwin
import PersistenceCore
// Blueprint: | `FileBackedDreamDiary.swift` | Publish and read checked file-backed diary entries |

public struct FileBackedDreamDiary: Sendable {
    private let diaryDir: URL
    // Do not store non-Sendable FileManager; use its default inline for read-only filesystem operations.
    private var fm: FileManager { .default }

    public init(dataRoot: URL) {
        self.diaryDir = dataRoot.appendingPathComponent("dream_diary", isDirectory: true)
    }

    public enum Location: Sendable { case active, includingArchives }
    public enum Filenames: Sendable { case markdown, dated, nightly }

    public struct DiaryFile: Sendable {
        public let name: String
        public let url: URL
        public let day: String?
        public var stem: String { (name as NSString).deletingPathExtension }
    }

    private static func day(from stem: String) -> String? {
        let day = String(stem.prefix(10))
        guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        if stem == day { return day }
        // Include collision copies retained by the archive writer under day-plus-UUID names.
        guard stem.dropFirst(10).first == "_", UUID(uuidString: String(stem.dropFirst(11))) != nil else { return nil }
        return day
    }

    /// Discovery cannot choose active/history coverage for callers; use local calendar days for window bounds.
    public func discover(
        in location: Location, matching filenames: Filenames,
        since: Date? = nil
    ) throws -> [DiaryFile] {
        var failure: (any Error)?
        let discovery = diaryFiles(in: location, matching: filenames) { _, error in
            if (error as? CocoaError)?.code != .fileReadNoSuchFile { failure = error }
        }
        if let failure { throw failure }
        return discovery.files.filter { file in
            guard let since else { return true }
            guard let day = file.day, let date = Self.localDate(from: day) else { return false }
            return date >= DreamREMSchedule.localCalendar().startOfDay(for: since)
        }
    }

    /// Include empty and absent traversal directories so later diary membership changes can reach the watcher.
    public func observationPaths() throws -> [URL] {
        var failure: (any Error)?
        let discovery = diaryFiles(in: .includingArchives, matching: .markdown) { _, error in
            let code = (error as? CocoaError)?.code
            if code != .fileReadNoSuchFile && code != .fileNoSuchFile { failure = error }
        }
        if let failure { throw failure }
        return discovery.directories + discovery.files.map(\.url)
    }

    private func materialize(_ file: DiaryFile, date: String) throws -> DreamEntry {
        let text = try String(contentsOf: file.url, encoding: .utf8)
        let attrs = try fm.attributesOfItem(atPath: file.url.path)
        return DreamEntry(date: date, filename: file.name, content: text,
            size: (attrs[.size] as? NSNumber)?.intValue,
            modifiedAt: (attrs[.modificationDate] as? Date).map(NativeTimestampFormat.plainZulu))
    }

    public func entriesSince(_ since: Date?) throws -> [DreamEntry] {
        try discover(in: .active, matching: .dated, since: since).map { file in
            try materialize(file, date: file.day!)
        }.sorted {
            $0.date == $1.date ? ($0.filename ?? "") < ($1.filename ?? "") : $0.date < $1.date
        }
    }

    private static func localDate(from day: String) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        return DreamREMSchedule.localCalendar().date(from: DateComponents(year: year, month: month, day: day))
    }

    private func diaryFiles(
        in location: Location, matching filenames: Filenames,
        onFailure: (URL, any Error) -> Void
    ) -> (files: [DiaryFile], storage: String, directories: [URL]) {
        var found: [DiaryFile] = []
        var storage = "readable"
        var directories: [URL] = []
        // An unreadable existing directory is failure; only an absent directory is an empty diary.
        func names(in directory: URL) -> [String] {
            directories.append(directory)
            do { return try fm.contentsOfDirectory(atPath: directory.path) } catch {
                if directory == diaryDir {
                    var isDirectory: ObjCBool = false
                    storage = fm.fileExists(atPath: directory.path, isDirectory: &isDirectory)
                        && isDirectory.boolValue ? "unreadable" : "missing"
                }
                onFailure(directory, error)
                return []
            }
        }
        func collect(in directory: URL) {
            for name in names(in: directory) {
                guard (filenames == .dated ? name.lowercased() : name).hasSuffix(".md") else { continue }
                let stem = (name as NSString).deletingPathExtension
                let day = Self.day(from: stem)
                if filenames == .dated && day == nil { continue }
                if filenames == .nightly && (day == nil || day != stem) { continue }
                found.append(DiaryFile(name: name, url: directory.appendingPathComponent(name), day: day))
            }
        }
        collect(in: diaryDir)
        if location == .includingArchives {
            let archive = diaryDir.appendingPathComponent("archive", isDirectory: true)
            for year in names(in: archive) {
                collect(in: archive.appendingPathComponent(year, isDirectory: true))
            }
        }
        return (found, storage, directories)
    }

    public struct DiaryListing: Sendable {
        public let entries: [DreamEntry]
        public let totalEntries: Int
        public let storage: String
        public let activeFilenames: Set<String>
        public let storageUnreadable: Bool
        public let failures: [String: String]
        public var unreadableEntries: Int { failures.count }
    }

    private struct ListingCacheKey: Hashable, Sendable {
        let root: String
        let limit: Int
    }

    private struct CachedListing: Sendable {
        let stamps: [String: SnapshotTailOpLog.FileStamp]
        let listing: DiaryListing
    }

    private static let listingCache = Mutex<[ListingCacheKey: CachedListing]>([:])

    private func listingStamps(limit clamped: Int) -> [String: SnapshotTailOpLog.FileStamp]? {
        guard let rootStamp = SnapshotTailOpLog.fileStamp(diaryDir) else { return nil }
        var stamps: [String: SnapshotTailOpLog.FileStamp] = [diaryDir.path: rootStamp]
        guard case .present = rootStamp else { return stamps }
        do {
            var files: [(name: String, url: URL)] = []
            for name in try fm.contentsOfDirectory(atPath: diaryDir.path) where name.hasSuffix(".md") {
                files.append((name: name, url: diaryDir.appendingPathComponent(name)))
            }
            let archive = diaryDir.appendingPathComponent("archive", isDirectory: true)
            guard let archiveStamp = SnapshotTailOpLog.fileStamp(archive) else { return nil }
            stamps[archive.path] = archiveStamp
            if case .present = archiveStamp {
                for year in try fm.contentsOfDirectory(atPath: archive.path) {
                    let yearDir = archive.appendingPathComponent(year, isDirectory: true)
                    guard let yearStamp = SnapshotTailOpLog.fileStamp(yearDir), case .present = yearStamp else { return nil }
                    stamps[yearDir.path] = yearStamp
                    for name in try fm.contentsOfDirectory(atPath: yearDir.path) where name.hasSuffix(".md") {
                        files.append((name: name, url: yearDir.appendingPathComponent(name)))
                    }
                }
            }
            for file in files.sorted(by: { $0.name > $1.name }).prefix(clamped) {
                guard let fileStamp = SnapshotTailOpLog.fileStamp(file.url), case .present = fileStamp else { return nil }
                stamps[file.url.path] = fileStamp
            }
            return stamps
        } catch {
            return nil
        }
    }

    public func listEntriesChecked(limit: Int) -> DiaryListing {
        let clamped = max(1, limit)
        let cacheKey = ListingCacheKey(root: diaryDir.standardizedFileURL.path, limit: clamped)
        let beforeStamps = listingStamps(limit: clamped)
        if let beforeStamps {
            if let hit = Self.listingCache.withLock({ cache -> DiaryListing? in
                guard let entry = cache[cacheKey], entry.stamps == beforeStamps else { return nil }
                return entry.listing
            }) {
                return hit
            }
        }
        var unreadableDirectory = false
        let discovered = diaryFiles(in: .includingArchives, matching: .markdown) { directory, _ in
            if fm.fileExists(atPath: directory.path) { unreadableDirectory = true }
        }
        let files = discovered.files
            .sorted { $0.name > $1.name }
            .prefix(clamped)
        var out: [DreamEntry] = []
        var failures: [String: String] = [:]
        for file in files {
            do {
                let entry = try materialize(file, date: file.stem)
                guard entry.size != nil, entry.modifiedAt != nil else { throw CocoaError(.fileReadUnknown) }
                out.append(entry)
            } catch { failures[file.url.path] = error.localizedDescription }
        }
        let listing = DiaryListing(
            entries: out, totalEntries: discovered.files.count,
            storage: discovered.storage,
            activeFilenames: Set(discovered.files.filter { $0.url.deletingLastPathComponent().path == diaryDir.path }.map(\.name)),
            storageUnreadable: unreadableDirectory, failures: failures)
        if !listing.storageUnreadable, listing.failures.isEmpty,
           let beforeStamps, let afterStamps = listingStamps(limit: clamped), beforeStamps == afterStamps {
            Self.listingCache.withLock { cache in
                if cache.count >= 16, cache[cacheKey] == nil { cache.removeAll(keepingCapacity: true) }
                cache[cacheKey] = CachedListing(stamps: afterStamps, listing: listing)
            }
        } else {
            Self.listingCache.withLock { _ = $0.removeValue(forKey: cacheKey) }
        }
        return listing
    }

    public enum ByDateResult: Sendable, Equatable {
        case badPath(storage: String)
        case notFound(storage: String)
        case entry(DreamEntry, archived: Bool)
    }

    public func getEntryResult(_ dateKey: String) throws -> ByDateResult {
        func storage() -> String {
            diaryFiles(in: .active, matching: .markdown) { _, _ in }.storage
        }
        let trimmed = dateKey.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .badPath(storage: storage()) }
        if ["diary", "today", "run"].contains(trimmed) { return .badPath(storage: storage()) }
        if trimmed.contains("/") || trimmed.contains("\\")
            || trimmed.contains("\0") || trimmed == "." || trimmed == ".."
            || trimmed.contains("..") {
            return .badPath(storage: storage())
        }
        var url = diaryDir.appendingPathComponent("\(trimmed).md")
        let resolvedDir = diaryDir.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedFile = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard let tail = NativeAgentWorkspaceRoot.relativePath(resolvedFile, under: resolvedDir), !tail.isEmpty else { return .badPath(storage: storage()) }

        // Archived entries use the same validated stem and containment rules as active entries.
        if !fm.fileExists(atPath: url.path) {
            let archived = diaryDir.appendingPathComponent("archive", isDirectory: true)
                .appendingPathComponent(String(trimmed.prefix(4)), isDirectory: true)
                .appendingPathComponent("\(trimmed).md")
            guard fm.fileExists(atPath: archived.path) else { return .notFound(storage: storage()) }
            guard let tail = NativeAgentWorkspaceRoot.relativePath(
                archived.standardizedFileURL.resolvingSymlinksInPath().path,
                under: resolvedDir
            ), !tail.isEmpty else {
                return .badPath(storage: storage())
            }
            url = archived
        }
        var entry = try materialize(DiaryFile(name: url.lastPathComponent, url: url, day: nil), date: trimmed)
        entry.size = entry.size ?? 0
        entry.modifiedAt = nil
        return .entry(entry, archived: url.deletingLastPathComponent() != diaryDir)
    }

    public func getEntry(_ dateKey: String) throws -> DreamEntry? {
        switch try getEntryResult(dateKey) {
        case .badPath, .notFound: return nil
        case .entry(let e, _): return e
        }
    }
}
