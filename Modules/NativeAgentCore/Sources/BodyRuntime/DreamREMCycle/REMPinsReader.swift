import Synchronization
import Foundation
import Darwin
import PersistenceCore
// Blueprint: | `REMPinsReader.swift` | Certify saved pins against GROWTH in mind and proposal revisions before recall |


public struct REMPin: Sendable, Codable, Equatable {
    public var id: String
    public var text: String
    public var createdAt: String

    public init(id: String, text: String, createdAt: String) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
    }
}


public enum REMPinsReader {
    public enum ReadError: Error, LocalizedError {
        case unavailable(URL, Error)

        public var errorDescription: String? {
            switch self {
            case .unavailable(let url, let error):
                return "REM pins unavailable at \(url.path): \(error.localizedDescription). Preserve the file and repair its owning index before retrying."
            }
        }
    }

    public static func read(dataRoot: URL) async throws -> [String: [REMPin]]? {
        try await REMPinsDecodedCache.shared.read(dataRoot: dataRoot)
    }

    public static func latest(_ index: [String: [REMPin]], latestN: Int = 3) -> [REMPin] {
        let all = index.keys.sorted().flatMap { index[$0] ?? [] }
        return Array(all.sorted { $0.createdAt > $1.createdAt }.prefix(latestN))
    }
}

private final class REMPinsDecodedCache: Sendable {
    static let shared = REMPinsDecodedCache()

    private typealias FileStamp = SnapshotTailOpLog.FileStamp

    private struct Entry: Sendable {
        let revisions: [FileStamp]
        let growth: String?
        let index: [String: [REMPin]]

        func holds(dataRoot: URL) async throws -> Bool {
            guard let growth else { return true }
            return try await REMConsolidator.growthText(dataRoot: dataRoot) == growth
        }
    }

    private let entries = Mutex<[String: Entry]>([:])
    func read(dataRoot: URL) async throws -> [String: [REMPin]]? {
        let url = REMConsolidator.pinsIndexURL(dataRoot: dataRoot)
        let key = url.standardizedFileURL.path
        do {
            let savedRevision = try indexRevision(url)
            guard savedRevision != .absent else {
                entries.withLock { _ = $0.removeValue(forKey: key) }
                return nil
            }
            let store = REMProposalStore(dataRoot: dataRoot)
            let sources = [store.proposalsURL, store.basePath]
            let revisions = try [savedRevision] + sources.map(sourceRevision)
            let previous = entries.withLock { $0[key] }.flatMap { $0.revisions == revisions ? $0 : nil }
            let entry: Entry
            if let previous, try await previous.holds(dataRoot: dataRoot) {
                entry = previous
            } else {
                var growth: String?
                let index = try await REMConsolidator.projectREMPins(store: store) {
                    let text = try await REMConsolidator.growthText(dataRoot: dataRoot)
                    growth = text
                    return text
                }
                entry = Entry(revisions: revisions, growth: growth, index: index)
            }
            guard try [indexRevision(url)] + sources.map(sourceRevision) == entry.revisions else {
                throw PersistenceCoreError.ioFailure("The pin index or its sources changed during validation.")
            }
            entries.withLock { entries in
                if entries[key] == nil, entries.count >= 64 {
                    entries.remove(at: entries.startIndex)
                }
                entries[key] = entry
            }
            return entry.index
        } catch {
            entries.withLock { _ = $0.removeValue(forKey: key) }
            throw REMPinsReader.ReadError.unavailable(url, error)
        }
    }

    private func indexRevision(_ url: URL) throws -> FileStamp {
        var info = stat()
        if unsafe lstat(url.path, &info) != 0 {
            let code = errno
            if code == ENOENT { return .absent }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        return FileStamp(info)
    }

    private func sourceRevision(_ url: URL) throws -> FileStamp {
        guard let stamp = SnapshotTailOpLog.fileStamp(url) else {
            throw PersistenceCoreError.ioFailure("Cannot inspect the pin source at \(url.path).")
        }
        return stamp
    }
}
