import Foundation
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import Darwin
// Blueprint: | `DelegationStatusProjector.swift` | Project retained delegation status from its sources |

public struct DelegationStatusProjector: Sendable {
    private let configRoot: URL
    private let dataRoot: URL

    private var directories: [URL] { CodexCompletionReadout.delegationDirectories(configRoot: configRoot, dataRoot: dataRoot) }

    package var watchedPaths: [URL] { directories }

    public init(configRoot: URL? = nil, dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
        self.configRoot = configRoot ?? InstallPaths.current.bridgeConfigRoot
    }

    /// One disk read reports all jobs and availability so cursors never advance past unreadable records.
    public func allJobsWithAvailability() -> (jobs: [DelegationReadout], allStoresReadable: Bool) {
        let snapshot = readSnapshot()
        return (
            snapshot.jobs,
            snapshot.sources.allSatisfy { $0.status == "available" || $0.status == "absent" }
        )
    }

    package func readSnapshot(limit: Int? = nil, offset: Int = 0,
                      agent: String? = nil, jobID: String? = nil) -> DelegationStatusReadSnapshot {
        let life: String
        do { life = try DataRootLife.current(in: dataRoot) }
        catch { return .init(jobs: [], sources: [.init(source: "life-id", agent: "self", status: "unavailable")], matchedCount: 0) }
        var rows: [DelegationReadout] = []
        var sources: [DelegationSourceAvailability] = []
        var seen: Set<String> = []
        for directory in directories {
            var lifecycles = Self.readDirectory(directory, source: "completion_lifecycle", agent: "self")
            for (url, rawState) in lifecycles.entries {
                let state = rawState.reading(life: life)
                guard let status = state.status else { continue }
                let id = state.deliveryId
                let principal: String
                do { principal = try state.knownPrincipal(dataRoot: dataRoot) ?? "unattributed" }
                catch {
                    lifecycles.availability.status = "partial"
                    lifecycles.availability.unreadableFiles += 1
                    let gap = "Transcript origin for lifecycle \(id) at \(url.path) could not be read: \(error.localizedDescription)"
                    lifecycles.availability.detail = [lifecycles.availability.detail, gap].compactMap { $0 }.joined(separator: "\n")
                    continue
                }
                var row = DelegationReadout(id: id, source: state.source ?? principal, agent: principal,
                    topicSlug: nil, deskHandle: nil, state: status == "delivered" ? "settled" : status, status: nil, runStatus: nil,
                    createdAt: nil, claimedAt: nil, startedAt: nil, lastLiveness: nil,
                    completedAt: nil, elapsedSeconds: nil, deliverySettled: status != "owed",
                    deliveryLost: nil, deliveryOutcome: status, completionTextHead: nil)
                row.completionDeliveryID = id
                row.deliveryUpdatedAt = state.updatedAt
                row.recordKind = "completion_lifecycle"
                row.recoveryNote = status == "stopped" ? DataRootLife.stoppedReason : url.path
                row.recencyKey = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(state.updatedAt)
                guard (agent == nil || row.agent == agent) && (jobID == nil || row.id == jobID),
                      seen.insert(row.source + ":" + id).inserted else { continue }
                rows.append(row)
            }
            sources.append(lifecycles.availability)
        }
        let matchedCount = rows.count
        rows.sort(by: Self.newestFirst)
        let page = Array(rows.dropFirst(min(offset, rows.count)).prefix(limit ?? rows.count))
        return DelegationStatusReadSnapshot(jobs: page, sources: sources, matchedCount: matchedCount)
    }

    static func newestFirst(_ lhs: DelegationReadout, _ rhs: DelegationReadout) -> Bool {
        switch (lhs.recencyKey, rhs.recencyKey) {
        case let (l?, r?) where l != r: return l > r
        case (nil, .some): return false
        case (.some, nil): return true
        default: return lhs.id > rhs.id
        }
    }

    private static let fileCache = DelegationFileCache()


    /// Only an initial missing-path error means absent. A later read failure or a wrong file kind is unavailable, never an empty healthy source.
    private static func sourceStatus(_ url: URL, expected: FileAttributeType) -> String {
        do {
            // Existing reads follow configured symlinks; availability is not a new path/authority restriction on those readable sources.
            let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
            return attributes[.type] as? FileAttributeType == expected ? "available" : "unavailable"
        } catch {
            let error = error as NSError
            return error.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code)
                ? "absent" : "unavailable"
        }
    }

    private static func readDirectory(_ directory: URL, source: String, agent: String)
        -> (entries: [(URL, CodexCompletionReadout)], availability: DelegationSourceAvailability) {
        var availability = DelegationSourceAvailability(source: source, agent: agent)
        availability.status = sourceStatus(directory, expected: .typeDirectory)
        guard availability.status == "available" else {
            fileCache.putJobs(directory.path, [:])
            return ([], availability)
        }
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: directory.path) }
        catch {
            fileCache.putJobs(directory.path, [:])
            availability.status = "unavailable"
            return ([], availability)
        }
        var entries: [(URL, CodexCompletionReadout)] = []
        let previous = fileCache.jobSnapshot(directory.path)
        var parsedFiles: [String: (stamp: SnapshotTailOpLog.FileStamp, entry: DelegationFileCache.Entry)] = [:]
        for name in names.filter({ $0.hasSuffix(".json") && !$0.hasPrefix(".") }).sorted() {
            let url = directory.appendingPathComponent(name)
            let stamp: SnapshotTailOpLog.FileStamp
            do { stamp = try DelegationFileCache.stamp(url) }
            catch {
                availability.unreadableFiles += 1
                continue
            }
            if let cached = previous[name], cached.stamp == stamp {
                parsedFiles[name] = cached
                switch cached.entry {
                case .decoded(let readout):
                    availability.readableRecords += 1
                    entries.append((url, readout))
                case .malformed(let detail):
                    availability.malformedRecords += 1
                    availability.detail = [availability.detail, detail].compactMap { $0 }.joined(separator: "\n")
                }
                continue
            }
            let data: Data
            do { data = try Data(contentsOf: url) }
            catch {
                availability.unreadableFiles += 1
                continue
            }
            let entry: DelegationFileCache.Entry
            do {
                let readout = try JSONDecoder().decode(CodexCompletionReadout.self, from: data)
                entry = .decoded(readout)
                availability.readableRecords += 1
                entries.append((url, readout))
            } catch {
                let gap = "Lifecycle record \(url.path) could not be decoded: \(error.localizedDescription)"
                entry = .malformed(gap)
                availability.malformedRecords += 1
                availability.detail = [availability.detail, gap].compactMap { $0 }.joined(separator: "\n")
            }
            if SnapshotTailOpLog.fileStamp(url) == stamp {
                parsedFiles[name] = (stamp, entry)
            }
        }
        fileCache.putJobs(directory.path, parsedFiles)
        if availability.unreadableFiles > 0 || availability.malformedRecords > 0 { availability.status = "partial" }
        return (entries, availability)
    }
}
