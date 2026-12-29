import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `FileSystemActions+Answers.swift` | What the file and git reads and the file changes answer with |

package struct FileEntry: DoorThing {
    package static let kind = "file"
    package static let identity = "path"

    package let path: String
    package let name: String
    package let isDirectory: Bool
    package let sizeBytes: Int64?
    package let modifiedAt: String?
    package let addedAt: String?
    package let createdAt: String?
    package let regular: Bool?
    package let allocatedBytes: Int64?
    package let sizeComplete: Bool?

    package init(_ url: URL, isDirectory: Bool, sizeBytes: Int64? = nil, modifiedAt: String? = nil, addedAt: String? = nil, createdAt: String? = nil, regular: Bool? = nil,
         allocatedBytes: Int64? = nil, sizeComplete: Bool? = nil) {
        path = url.path
        name = url.lastPathComponent
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
        self.addedAt = addedAt
        self.createdAt = createdAt
        self.regular = regular
        self.allocatedBytes = allocatedBytes
        self.sizeComplete = sizeComplete
    }
}

package struct FolderListing: DoorAnswer {
    package let entries: [FileEntry]
    package let path: String
    package let count: Int
    package let sheet: String?
    package let totalMatching: Int
    package let totalVisible: Int
    package let observedAt: String?
    package let hasMore: Bool
    package let truncated: Bool
    package let next: JSONValue?
    package let sort: String
    package let nameContains: String
    package let caseSensitive: Bool
    package let offset: Int
    package let coverage: String
    package let allocatedBytes: Int64?
    package let sizeComplete: Bool?
    package let listingComplete: Bool?
    package let partialPaths: [String]?
    package let timeBudgetSeconds: Int?
}

package struct FileWritten: DoorAnswer {
    package let path: String
    package let bytesWritten: Int
    package let append: Bool
    package let contentSha256: String?
    package let beforeContent: String?
    package let afterContent: String?
    package let concurrentWrite: Bool?
    package let writeObservation: String?

    init(_ url: URL, bytesWritten: Int, append: Bool, contentSha256: String?, beforeContent: String?, afterContent: String?,
         seen: PhysiologySelfWriteRegistry.Confirmation) {
        path = url.path
        self.bytesWritten = bytesWritten
        self.append = append
        self.contentSha256 = contentSha256
        self.beforeContent = beforeContent
        self.afterContent = afterContent
        concurrentWrite = seen.receipt["concurrent_write"]?.boolValue
        writeObservation = seen.receipt["write_observation"]?.stringValue
    }
}

package struct FileMoved: DoorAnswer {
    package let path: String
    package let from: String
    package let concurrentWrite: Bool?
    package let writeObservation: String?

    init(from source: URL, to target: URL, seen: [PhysiologySelfWriteRegistry.Confirmation]) {
        path = target.path
        from = source.path
        let receipts = seen.map(\.receipt)
        concurrentWrite = receipts.lazy.compactMap { $0["concurrent_write"]?.boolValue }.first
        writeObservation = receipts.lazy.compactMap { $0["write_observation"]?.stringValue }.first
    }
}

package struct FileTrashed: DoorAnswer {
    package let path: String
    package let trashPath: String?
    package let concurrentWrite: Bool?
    package let writeObservation: String?

    init(_ url: URL, trashPath: String?, seen: PhysiologySelfWriteRegistry.Confirmation) {
        path = url.path
        self.trashPath = trashPath
        concurrentWrite = seen.receipt["concurrent_write"]?.boolValue
        writeObservation = seen.receipt["write_observation"]?.stringValue
    }
}

package struct FileReading: DoorAnswer {
    package struct Line: DoorAnswer {
        package let line: Int
        package let text: String
        package var page: Int?
        package var paragraph: Int?
        package var total: Int?
    }

    package struct Member: DoorAnswer {
        package let name: String
        package let result: JSONValue
    }

    package var content: String?
    package var excerpt: String?
    package var records: [Line]?
    package var files: [Member]?
    package var path: String
    package var readMode: String?
    package var hasMore: Bool?
    package var next: JSONValue?
    package var version: String?
    package var position: String?
    package var startLine: Int?
    package var endLine: Int?
    package var totalLines: Int?
    package var bytes: Int64?
    package var offset: Int?
    package var returnedBytes: Int?
    package var maxBytes: Int?
    package var truncated: Bool?
    package var contentSha256: String?
    package var encoding: String?
    package var lineage: String?
    package var lineageNote: String?
    package var fromLine: Int?
    package var query: String?
    package var match: String?
    package var matched: Int?
    package var created: JSONValue?
    package var searched: Int?
    package var matchingLines: Int?
    package var unread: [JSONValue]?
    package var filesLeft: Int?
    package var coverage: JSONValue?
    package var omitted: Int?
    package var note: String?
    package var pendingPictures: Int?
    package var textMissing: String?
    package var nextCall: JSONValue?
    package var imagePixels: Bool?
    package var look: String?
    package var shows: JSONValue?
    package var redacted: Bool?
    package var ocr: String?
    package var pageReadings: JSONValue?
    package var name: String?
    package var type: String?
    package var kind: String?
    package var width: Int?
    package var height: Int?
    package var sourceWidth: Int?
    package var sourceHeight: Int?
    package var wholeWidth: Int?
    package var wholeHeight: Int?
    package var crop: JSONValue?
    package var notShown: JSONValue?
    package var lookError: String?
    package var seconds: Double?
    package var nominalFps: Double?
    package var sound: JSONValue?
    package var speech: String?
    package var unsure: [String]?
    package var take: JSONValue?
    package var takeError: String?
    package var documentPages: Int?
    package var incompleteFromPage: Int?
    package var pagesWithoutText: [Int]?
    package var redactions: JSONValue?
    package var message: String?
    package var nearest: [Line]?

    init(_ url: URL, readMode: String? = nil, bytes: Int64? = nil) {
        path = url.path
        self.readMode = readMode
        self.bytes = bytes
    }

    var read: JSONValue { FileSystemActions.told(self, status: "ok", ["ok": .bool(true)]) }
}

package struct GrepMatches: DoorAnswer {
    package struct Coverage: DoorAnswer {
        package let complete: Bool
        package let filesInScope: Int?
        package let scope: String
        package let matchesAreTotal: Bool
        package let observedMatchesLowerBound: Int
        package let omittedObservedMatches: Int
        package let matchLimitReached: Bool
        package let outputTruncated: Bool
        package let outputCharacterLimit: Int
        package let captureTruncated: Bool
        package let captureByteLimit: Int
        package let gapCount: Int
        package let gapsOmitted: Int
    }

    package let output: String
    package let matches: Int
    package let path: String
    package let pattern: String
    package let coverage: Coverage
    package let gaps: [JSONValue]
    package let coverageNote: String?
    package let timedOut: Bool
    package let deadlineSeconds: Int
    package let nextCall: JSONValue?
}

package struct GitCommit: DoorAnswer {
    package let hash: String
    package let subject: String
    package let author: String?
    package let date: String?
    package let files: [String]?
}

package struct GitStatus: DoorAnswer {
    package let branch: String
    package let clean: Bool
    package let staged: [String]
    package let unstaged: [String]
    package let untracked: [String]
    package let ahead: Int
    package let behind: Int
    package let upstream: String?
    package var cwd: String
    package var commits: [GitCommit]?
    package var commitsHasMore: Bool?
    package var historyState: String?
}

package struct GitDiff: DoorAnswer {
    package let diff: String
    package let cwd: String
    package let bytes: Int
    package let staged: Bool
    package let since: String?
}

package struct GitLog: DoorAnswer {
    package let commits: [GitCommit]
    package let files: [String]
    package let count: Int
    package let hasMore: Bool
    package let cwd: String
    package let since: String?
    package let historyState: String
    package let coverage: String
}

extension FileSystemActions {
    static func told(_ answer: some DoorAnswer, status: String = "completed", _ receipt: [String: JSONValue] = [:]) -> JSONValue {
        do { return try answer.answer(status: status, receipt) }
        catch { return errResult("The answer could not be written: \(error.localizedDescription)", code: "answer_unwritten") }
    }
}
