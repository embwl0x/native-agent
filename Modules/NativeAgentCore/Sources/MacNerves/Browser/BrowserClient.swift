import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `BrowserClient.swift` | Owner recovery and damaged-run status; capture paths; WebKit owns website data |

public struct BrowserClient: Sendable {
    public let runsPath: URL
    public let receiptsPath: URL
    public let sourcesDir: URL
    public let screenshotsDir: URL
    let now: @Sendable () -> Date

    public var nativeActionsReceiptsPath: URL {
        runsPath.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("actions/receipts.jsonl")
    }

    var dataRoot: URL {
        runsPath.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    public init(
        runsPath: URL,
        receiptsPath: URL,
        sourcesDir: URL,
        screenshotsDir: URL,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.runsPath = runsPath
        self.receiptsPath = receiptsPath
        self.sourcesDir = sourcesDir
        self.screenshotsDir = screenshotsDir
        self.now = now
    }

    public static func defaultClient(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> BrowserClient {
        let browser = dataRoot
            .appendingPathComponent("native_power", isDirectory: true)
            .appendingPathComponent("browser", isDirectory: true)
        return BrowserClient(
            runsPath: browser.appendingPathComponent("runs.json"),
            receiptsPath: browser.appendingPathComponent("receipts.jsonl"),
            sourcesDir: browser.appendingPathComponent("sources", isDirectory: true),
            screenshotsDir: browser.appendingPathComponent("screenshots", isDirectory: true)
        )
    }

    public func browserStatus() async throws -> JSONValue {
        async let runsRead = Self.readCanonicalRuns(at: runsPath,
            malformed: PersistenceCoreError.ioFailure("The browser run feed is malformed."), regularFileOnly: true)
        async let receiptsRead = DurableFiles.tailJSONLReadReceipt(receiptsPath,
            limit: 20, maxBytes: 1_048_576, regularFileOnly: true)
        let (runRead, receiptRead) = try await (runsRead, receiptsRead)
        let recoveryIssue = self.recoveryIssue
        guard runRead.sourcePresent || receiptRead.sourcePresent else {
            return .object([
                "status": .string(recoveryIssue == nil ? "unmeasured" : "unavailable"),
                "recoveryIssue": recoveryIssue.map(JSONValue.string) ?? .null,
                "createdAt": .string(NativeTimestampFormat.sixDigitUTCOffset(now())),
            ])
        }
        let runs = runRead.rows
        let admissionIssues = runs.filter { $0.objectValue?["blocksNewEffects"] == .bool(true) }

        let activeRuns = runs.filter { RunState($0.objectValue)?.canCancel == true }

        guard receiptRead.malformedJSONRowCount == 0,
              receiptRead.rows.allSatisfy({ if case .object = $0 { return true }; return false }),
              receiptRead.physicalRowsScanned > 0 || receiptRead.bytesRead == 0 else {
            throw PersistenceCoreError.ioFailure("The browser receipt feed is malformed.")
        }
        let receipts = receiptRead.rows
        let artifactKeys: Set<String> = [
            "url", "title", "ipcUrl", "ipcTitle", "httpStatus", "textPath", "htmlPath", "linksPath", "pngPath", "path",
            "textChars", "linkCount", "captureRetention", "openError", "canceled"
        ]
        let receiptKeys = Set([
            "id", "transitionId", "domain", "status", "opened", "dryRun", "createdAt", "updatedAt", "completedAt", "verificationStatus",
            "outcomeKind", "errorCode", "sourceReceipt", "screenshotReceipt"
        ])
            .union(artifactKeys)
        let latestReceipt = receipts.last.map { value -> JSONValue in
            guard case .object(let row) = value else { return .null }
            return .object(row.filter { receiptKeys.contains($0.key) }.mapValues { value in
                guard case .object(let artifact) = value else { return value }
                return .object(artifact.filter { artifactKeys.contains($0.key) })
            })
        } ?? .null

        return .object([
            "status": .string(recoveryIssue == nil && admissionIssues.isEmpty ? "ready" : "unavailable"),
            "recoveryIssue": recoveryIssue.map(JSONValue.string) ?? .null,
            "admissionIssues": .array(admissionIssues),
            "unavailableRuns": .array(runs.filter { $0.objectValue?["status"] == .string("unavailable") }),
            "sourcePath": .string(sourcesDir.path),
            "screenshotPath": .string(screenshotsDir.path),
            "activeRuns": .array(activeRuns),
            "receiptCount": .int(Int64(receipts.count)),
            "receiptPath": .string(receiptsPath.path),
            "latestReceipt": latestReceipt,
            "createdAt": .string(NativeTimestampFormat.sixDigitUTCOffset(now())),
        ])
    }
}
