import Foundation
import NativeAgentShared
// Blueprint: | `DiskHygieneReport.swift` | Measured disk use, offenders and per-owner read failures |

public struct DiskHygieneOffender: Sendable, Equatable {
    public let relativePath: String
    public let sizeBytes: Int64

    public init(relativePath: String, sizeBytes: Int64) {
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
    }
}

public struct DiskHygieneReport: Sendable, Equatable {
    public let startedAt: Date
    public let storageBytes: [String: Int64]
    public let largeFiles: [DiskHygieneOffender]
    public let largeDirectories: [DiskHygieneOffender]
    public let totalBytes: Int64
    public let staticModelBytes: Int64
    public var dynamicBytes: Int64 { totalBytes - staticModelBytes }
    public let totalOverBudget: Bool
    public let truncated: Bool
    public let depthTruncated: Bool
    public let readFailed: Bool
    public let readFailures: [String]

    public var tripped: Bool {
        !largeFiles.isEmpty || !largeDirectories.isEmpty || totalOverBudget
    }

    public init(
        largeFiles: [DiskHygieneOffender],
        totalBytes: Int64,
        totalOverBudget: Bool,
        truncated: Bool = false,
        depthTruncated: Bool = false,
        readFailed: Bool = false,
        readFailures: [String] = [],
        largeDirectories: [DiskHygieneOffender] = [],
        staticModelBytes: Int64 = 0,
        storageBytes: [String: Int64] = [:],
        startedAt: Date = Date()
    ) {
        self.largeFiles = largeFiles
        self.largeDirectories = largeDirectories
        self.totalBytes = totalBytes
        self.staticModelBytes = staticModelBytes
        self.storageBytes = storageBytes
        self.startedAt = startedAt
        self.totalOverBudget = totalOverBudget
        self.truncated = truncated
        self.depthTruncated = depthTruncated
        self.readFailed = readFailed || !readFailures.isEmpty
        self.readFailures = readFailures
    }
}
