import Synchronization
import Foundation
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import Darwin
import MacNerves
import DeskCore
import SenseCore
import AppKit
// Blueprint: | `DelegationFileCache.swift` | Cache checked delegation reads by source identity |

/// Reuse parses by regular-file stamp, but rerun time-dependent projections on every read.
final class DelegationFileCache: Sendable {
    enum Entry: Sendable {
        case decoded(CodexCompletionReadout)
        case malformed(String)
    }

    private let jobs = Mutex<[String: [String: (stamp: SnapshotTailOpLog.FileStamp, entry: Entry)]]>([:])

    static func stamp(_ url: URL) throws -> SnapshotTailOpLog.FileStamp {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        return SnapshotTailOpLog.FileStamp(info)
    }

    func jobSnapshot(_ directory: String) -> [String: (stamp: SnapshotTailOpLog.FileStamp, entry: Entry)] {
        jobs.withLock { jobs in jobs[directory] ?? [:] }
    }
    func putJobs(_ directory: String, _ files: [String: (stamp: SnapshotTailOpLog.FileStamp, entry: Entry)]) {
        jobs.withLock { jobs in jobs[directory] = files }
    }
}
