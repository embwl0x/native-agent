import Foundation

// Blueprint: | `ICloudSyncStatePaths.swift` | `ICloudSyncStatePaths`; Local bookkeeping and read-only bridge health. |

public struct ICloudBridgeHealthSnapshot: Sendable {
    public enum Health: Sendable {
        case unmeasured, available, signedOut, notEntitled, quotaExceeded
        case accountFailure(code: Int, detail: String)
        case unavailable(String)
        case pairedElsewhere
    }

    public let health: Health
    public let sendMeasured: Bool
    public let sendFailures: [String: Health]
    public let pairedPhones: Int?

    public init(health: Health,
                sendMeasured: Bool = false, sendFailures: [String: Health] = [:], pairedPhones: Int? = nil) {
        self.health = health
        self.sendMeasured = sendMeasured
        self.sendFailures = sendFailures
        self.pairedPhones = pairedPhones
    }
}

@MainActor
public enum ICloudBridgeHealthReader {
    private static var readers: [String: @MainActor () -> ICloudBridgeHealthSnapshot?] = [:]

    public static func register(dataRoot: URL, read: @escaping @MainActor () -> ICloudBridgeHealthSnapshot?) {
        readers[dataRoot.standardizedFileURL.path] = read
    }

    public static func snapshot(dataRoot: URL) -> ICloudBridgeHealthSnapshot? {
        readers[dataRoot.standardizedFileURL.path]?()
    }
}

public enum ICloudSyncStatePaths {
    public static func stateDirectory(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("icloud", isDirectory: true)
    }

    public static func accountFailure(dataRoot: URL) -> URL {
        stateDirectory(dataRoot: dataRoot).appendingPathComponent("account_failure.json")
    }

    public static func processedIds(dataRoot: URL) -> URL {
        stateDirectory(dataRoot: dataRoot).appendingPathComponent("processed_ids.json")
    }

    public static func processedIdsCorruptBackup(dataRoot: URL) -> URL {
        stateDirectory(dataRoot: dataRoot).appendingPathComponent("processed_ids.corrupt.json")
    }

    public static func completedUnarchivedDirectory(dataRoot: URL) -> URL {
        stateDirectory(dataRoot: dataRoot)
            .appendingPathComponent("completed-unarchived", isDirectory: true)
    }

    public static let completedUnarchivedExtension = "completed-unarchived"

    public static func completedUnarchivedMarker(dataRoot: URL, msgId: String) -> URL {
        completedUnarchivedDirectory(dataRoot: dataRoot)
            .appendingPathComponent("\(msgId).\(completedUnarchivedExtension)")
    }

    public static func snapshotSkips(dataRoot: URL) -> URL {
        stateDirectory(dataRoot: dataRoot).appendingPathComponent("snapshot_skips.json")
    }

    public static func completedUnarchivedMsgIds(dataRoot: URL) throws -> [String] {
        let dir = completedUnarchivedDirectory(dataRoot: dataRoot)
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        return items
            .filter { $0.pathExtension == completedUnarchivedExtension }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }
}
