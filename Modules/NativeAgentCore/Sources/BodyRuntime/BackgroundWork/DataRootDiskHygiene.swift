import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `DataRootDiskHygiene.swift` | Measure disk use and classify storage residue |

public enum DataRootDiskHygiene {
    public static let defaultSingleFileThreshold: Int64 = 1024 * 1024 * 1024
    public static let defaultTotalThreshold: Int64 = 1024 * 1024 * 1024

    public static let defaultDirectoryThreshold: Int64 = 128 * 1024 * 1024

    /// Bound synchronous scanning to protect responsiveness.
    public static let defaultMaxScannedEntries = 50_000

    /// A depth limit complements the entry budget for deeply nested trees.
    public static let defaultMaxDepth = 7

    public static func scan(dataRoot: URL) -> DiskHygieneReport {
        let startedAt = Date()
        let fm = FileManager.default
        var total: Int64 = 0
        var staticModelBytes: Int64 = 0
        var readFailed = false
        var readFailures: [String] = []
        let staticFiles: Set<String>
        do { staticFiles = try CoreMLEmbedderCheck.installedModelStorageFiles(dataRoot: dataRoot) }
        catch {
            nativeLog("Disk hygiene: installed model assets unavailable for accounting: %@", String(describing: error))
            staticFiles = []
            readFailed = true
            readFailures.append("installed embedding metadata: \(error.localizedDescription)")
        }
        var offenders: [DiskHygieneOffender] = []
        var scanned = 0
        var truncated = false
        var depthTruncated = false
        var directoryBytes: [String: Int64] = [:]
        var fileBytes: [String: Int64] = [:]
        var hasOffendingChild: Set<String> = []

        @discardableResult
        func walk(_ dir: URL, depth: Int) -> Int64 {
            var subtree: Int64 = 0
            defer {
                if depth > 0 {
                    let rel = relativePath(of: dir, under: dataRoot)
                    directoryBytes[rel] = subtree
                    if subtree > defaultDirectoryThreshold {
                        var parent = (rel as NSString).deletingLastPathComponent
                        while !parent.isEmpty {
                            hasOffendingChild.insert(parent)
                            parent = (parent as NSString).deletingLastPathComponent
                        }
                    }
                }
            }
            guard !truncated else { return subtree }
            let entries: [URL]
            do {
                entries = try fm.contentsOfDirectory(at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey], options: [])
            } catch {
                readFailed = true
                readFailures.append("\(relativePath(of: dir, under: dataRoot)): \(error.localizedDescription)")
                return subtree
            }
            for entry in entries {
                scanned += 1
                if scanned > defaultMaxScannedEntries { truncated = true; return subtree }
                let values: URLResourceValues
                do {
                    values = try entry.resourceValues(forKeys: [
                        .isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                    guard values.isSymbolicLink != nil, values.isDirectory != nil,
                          values.isRegularFile != nil else { throw CocoaError(.fileReadUnknown) }
                } catch {
                    readFailed = true
                    readFailures.append("\(relativePath(of: entry, under: dataRoot)): \(error.localizedDescription)")
                    continue
                }
                if values.isSymbolicLink == true { continue }
                if values.isDirectory == true {
                    if depth < defaultMaxDepth {
                        subtree += walk(entry, depth: depth + 1)
                    } else {
                        depthTruncated = true
                    }
                    continue
                }
                if values.isRegularFile == true {
                    guard let fileSize = values.fileSize else {
                        readFailed = true
                        readFailures.append("\(relativePath(of: entry, under: dataRoot)): file size unavailable")
                        continue
                    }
                    let size = Int64(fileSize)
                    total += size
                    if staticFiles.contains(entry.standardizedFileURL.path) {
                        staticModelBytes += size
                        continue
                    }
                    subtree += size
                    fileBytes[relativePath(of: entry, under: dataRoot)] = size
                    if size > defaultSingleFileThreshold {
                        offenders.append(DiskHygieneOffender(
                            relativePath: relativePath(of: entry, under: dataRoot),
                            sizeBytes: size
                        ))
                    }
                }
            }
            return subtree
        }

        do {
            _ = try fm.attributesOfItem(atPath: dataRoot.path)
            walk(dataRoot, depth: 0)
        } catch CocoaError.fileReadNoSuchFile {
        } catch {
            readFailed = true
            readFailures.append("data root: \(error.localizedDescription)")
        }
        offenders.sort { $0.sizeBytes > $1.sizeBytes }
        let directoryOffenders = directoryBytes
            .filter { rel, bytes in
                (bytes > defaultDirectoryThreshold && !hasOffendingChild.contains(rel))
                    // Residue is actionable at any size and belongs to one finding at its root.
                    || isResidue(relativePath: rel)
            }
            .filter { rel, _ in
                !isResidueDescendant(relativePath: rel)
            }
            .map { DiskHygieneOffender(relativePath: $0.key, sizeBytes: $0.value) }
            .sorted { $0.sizeBytes > $1.sizeBytes }
        return DiskHygieneReport(
            largeFiles: offenders,
            totalBytes: total,
            totalOverBudget: total - staticModelBytes > defaultTotalThreshold,
            truncated: truncated,
            depthTruncated: depthTruncated,
            readFailed: readFailed,
            readFailures: readFailures,
            largeDirectories: directoryOffenders,
            staticModelBytes: staticModelBytes,
            storageBytes: directoryBytes.merging(fileBytes) { a, _ in a },
            startedAt: startedAt
        )
    }

    /// Fold case because typical APFS volumes address differently cased paths as the same directory.
    public static func isResidue(relativePath: String) -> Bool {
        let normalized = relativePath.lowercased()
        return residueRelativePrefixes.contains { $0.lowercased() == normalized }
    }

    static func isResidueDescendant(relativePath: String) -> Bool {
        let normalized = relativePath.lowercased()
        return residueRelativePrefixes.contains {
            normalized.hasPrefix($0.lowercased() + "/")
        }
    }

    /// Keep paths relative or basename-only so notifications never expose the absolute path.
    static func relativePath(of entry: URL, under root: URL) -> String {
        NativeAgentWorkspaceRoot.relativePath(entry.standardizedFileURL.path, under: root.standardizedFileURL.path)
            ?? entry.lastPathComponent
    }


    public static let residueRelativePrefixes = ["extras/hf_cache"]

    public static func humanSize(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return String(format: unit == 0 ? "%.0f %@" : "%.1f %@", value, units[unit])
    }
}
