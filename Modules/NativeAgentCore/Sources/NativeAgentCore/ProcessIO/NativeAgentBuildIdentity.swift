import Foundation
import CoreFoundation
import Darwin
import NativeAgentShared
// Blueprint: | `NativeAgentBuildIdentity.swift` | checked process-cached current app stamps; `writeLaunchStamp` returns the preceding version and refuses incomplete identity |

public struct NativeAgentBuildIdentity: Sendable, Equatable {
    public let version: String
    public let build: String
    public let sourceRevision: String?
    public let sourceDirty: Bool?
    public let sourceContentID: String?
    public let unavailableReason: String?

    private init(version: String, build: String, sourceRevision: String, sourceDirty: Bool, sourceContentID: String) {
        self.version = version
        self.build = build
        self.sourceRevision = sourceRevision
        self.sourceDirty = sourceDirty
        self.sourceContentID = sourceContentID
        self.unavailableReason = nil
    }

    private init(unavailable reason: String) {
        version = "unavailable"
        build = "unavailable"
        sourceRevision = nil
        sourceDirty = nil
        sourceContentID = nil
        unavailableReason = reason
    }

    public var description: String {
        if let unavailableReason { return "Build identity unavailable: \(unavailableReason)" }
        return "\(version) (\(build))"
    }

    public static let current: NativeAgentBuildIdentity = {
        from(infoDictionary: Bundle.main.infoDictionary ?? [:], resourcesURL: Bundle.main.resourceURL)
    }()

    public static func from(
        infoDictionary: [String: Any],
        resourcesURL: URL?
    ) -> NativeAgentBuildIdentity {
        guard let version = (infoDictionary["CFBundleShortVersionString"] as? String).trimmedNonEmpty,
              let build = (infoDictionary["CFBundleVersion"] as? String).trimmedNonEmpty,
              let revision = (infoDictionary["NativeAgentSourceRevision"] as? String).trimmedNonEmpty,
              Self.isFullGitObjectID(revision),
              let dirty = infoDictionary["NativeAgentSourceDirty"] as? NSNumber,
              CFGetTypeID(dirty) == CFBooleanGetTypeID(),
              let contentID = (infoDictionary["NativeAgentSourceContentID"] as? String).trimmedNonEmpty,
              Self.isFullGitObjectID(contentID),
              let resourcesURL else {
            return Self(unavailable: """
                This process has no complete current app stamp. Rebuild and install the app; command-line processes have no app identity.
                """)
        }
        do {
            let resourceRevision = try String(contentsOf: resourcesURL.appendingPathComponent("VERSION_SHA"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard resourceRevision.lowercased() == revision.lowercased() else {
                return Self(unavailable: "Info.plist and VERSION_SHA disagree. Rebuild and install the app.")
            }
        } catch {
            return Self(unavailable: "VERSION_SHA could not be read: \(error.localizedDescription). Rebuild and install the app.")
        }
        return Self(version: version, build: build, sourceRevision: revision.lowercased(),
                    sourceDirty: dirty.boolValue, sourceContentID: contentID.lowercased())
    }

    public var exactSourceRevision: String? {
        guard sourceDirty == false,
              let sourceRevision,
              Self.isFullGitObjectID(sourceRevision) else {
            return nil
        }
        return sourceRevision.lowercased()
    }

    public var bridgePayload: [String: Any] {
        [
            "version": unavailableReason == nil ? version as Any : NSNull(),
            "build": unavailableReason == nil ? build as Any : NSNull(),
            "sourceRevision": sourceRevision ?? NSNull(),
            "sourceDirty": sourceDirty.map { $0 as Any } ?? NSNull(),
            "sourceContentID": sourceContentID ?? NSNull(),
            "exactSourceRevision": exactSourceRevision ?? NSNull(),
            "unavailableReason": unavailableReason ?? NSNull(),
        ]
    }

    public static let launchStampFilename = "build_launch.json"

    @discardableResult public func writeLaunchStamp(root: URL, at: Date = Date()) throws -> String? {
        let prior = try readLaunchStamp(root: root, at: at)
        let path = root.appendingPathComponent(Self.launchStampFilename)
        let writtenAt = NativeTimestampFormat.plainZulu(at)
        let payload: [String: Any] = [
            "version": version,
            "build": build,
            "sourceRevision": sourceRevision ?? NSNull(),
            "sourceDirty": sourceDirty.map { $0 as Any } ?? NSNull(),
            "sourceContentID": sourceContentID ?? NSNull(),
            "writtenAt": writtenAt,
            "firstLaunchedAt": prior?.first?.text ?? writtenAt,
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
        ]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            .write(to: path, options: .atomic)
        return prior?.version
    }

    public func firstLaunch(root: URL, at: Date) throws -> Date? {
        try readLaunchStamp(root: root, at: at)?.first?.date
    }

    private func readLaunchStamp(root: URL, at: Date) throws -> (version: String, first: (text: String, date: Date)?)? {
        if let unavailableReason {
            throw NSError(domain: "NativeAgentBuildIdentity", code: 1, userInfo: [NSLocalizedDescriptionKey: unavailableReason])
        }
        let path = root.appendingPathComponent(Self.launchStampFilename)
        let invalid = CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path.path])
        let data: Data
        do { data = try VolumeIO.contents(of: path) }
        catch CocoaError.fileReadNoSuchFile {
            var entry = stat()
            guard unsafe lstat(path.path, &entry) == -1, errno == ENOENT else { throw invalid }
            return nil
        }

        guard let stamp = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stampedVersion = (stamp["version"] as? String).trimmedNonEmpty,
              let stampedBuild = (stamp["build"] as? String).trimmedNonEmpty else { throw invalid }

        let legacy = stamp["firstLaunchedAt"] == nil
        let revision = try Self.launchObjectID(stamp["sourceRevision"], legacy: legacy, invalid: invalid)
        let content = try Self.launchObjectID(stamp["sourceContentID"], legacy: legacy, invalid: invalid)
        let timestamp = legacy ? stamp["writtenAt"] : stamp["firstLaunchedAt"]
        guard let text = timestamp as? String,
              let date = NativeTimestampFormat.parseISO8601FractionalFirst(text) else { throw invalid }

        if stampedVersion != version || stampedBuild != build
            || (revision != nil && revision != sourceRevision) || (content != nil && content != sourceContentID) {
            return (stampedVersion, nil)
        }
        guard revision != nil, content != nil, date <= at else { throw invalid }
        return (stampedVersion, (text, date))
    }

    private static func launchObjectID(_ value: Any?, legacy: Bool, invalid: CocoaError) throws -> String? {
        if legacy && (value == nil || value is NSNull) { return nil }
        guard let value = value as? String, isFullGitObjectID(value) else { throw invalid }
        return value.lowercased()
    }

    private static func isFullGitObjectID(_ value: String) -> Bool {
        guard value.count == 40 || value.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy {
            (48...57).contains($0.value)
                || (65...70).contains($0.value)
                || (97...102).contains($0.value)
        }
    }
}
