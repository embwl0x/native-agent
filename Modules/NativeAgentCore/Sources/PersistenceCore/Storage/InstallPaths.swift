import Foundation
import Darwin
import NativeAgentShared
import NativeAgentCore
// Blueprint: | `InstallPaths.swift` | Install-owned ports, bridge paths and Chrome relay identity, and whether this copy runs from a disk image or a temporary place. |

public struct InstallPaths: Sendable {
    public static let privateBundleIdentifier = "com.example.nativeagent.mac"
    public static let current: InstallPaths = {
        let app = Bundle.main.executableURL?.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return InstallPaths(bundleIdentifier: currentAppBundleIdentifier()
            ?? app.flatMap { $0.pathExtension == "app" ? Bundle(url: $0)?.bundleIdentifier : nil })
    }()
    public let bundleIdentifier: String
    public let home: URL

    public init(bundleIdentifier: String? = currentAppBundleIdentifier(),
                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.bundleIdentifier = bundleIdentifier ?? Self.privateBundleIdentifier
        self.home = home
    }

    public var usesPrimaryPaths: Bool {
        bundleIdentifier == Self.privateBundleIdentifier || bundleIdentifier == canonicalPublicBundleIdentifier
    }
    public func name(_ base: String) -> String {
        usesPrimaryPaths ? base : base + "-" + bundleIdentifier
    }
    public var bridgeConfigRelativePath: String { usesPrimaryPaths ? ".config" : ".config/" + bundleIdentifier }
    public var bridgeConfigRoot: URL { home.appendingPathComponent(bridgeConfigRelativePath, isDirectory: true) }
    public var chromeSocket: URL {
        home.appendingPathComponent(".config/" + bundleIdentifier + "/chrome.sock")
    }
    public struct LoopbackPorts: Sendable, Equatable {
        public let bridge: UInt16
        public let browserIPC: UInt16
    }
    public func loopbackPorts(
        secondary: Bool = UserDefaults.standard.bool(forKey: "NativeAgentSecondaryInstall")
    ) -> LoopbackPorts {
        guard secondary || !usesPrimaryPaths else { return LoopbackPorts(bridge: 8771, browserIPC: 8766) }
        var hash: UInt32 = 2_166_136_261
        for byte in bundleIdentifier.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        let base = UInt16(18_700 + Int(hash % 100) * 10)
        return LoopbackPorts(bridge: base + 1, browserIPC: base + 6)
    }
    public var chromeManifest: URL {
        home.appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nativeagent.chrome.json")
    }
    public func agentHostEntryName(
        secondary: Bool = UserDefaults.standard.bool(forKey: "NativeAgentSecondaryInstall")
    ) -> String {
        (secondary ? "nativeagent-" + bundleIdentifier : name("nativeagent"))
            .replacingOccurrences(of: "_", with: "__").replacingOccurrences(of: ".", with: "_d")
    }
    public func bridgeConfigRoot(dataRoot: URL, defaultRoot: URL? = nil,
                                 secondary: Bool = UserDefaults.standard.bool(forKey: "NativeAgentSecondaryInstall")) -> URL {
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "NATIVE_AGENT_DATA_ROOT")
        return !secondary && dataRoot.resolvingSymlinksInPath().path == (defaultRoot ?? defaultDataRoot(environment: environment))
            .resolvingSymlinksInPath().path
            ? bridgeConfigRoot : dataRoot.appendingPathComponent("bridge-config", isDirectory: true)
    }
    public func bridgeDiscoveryDirectory(dataRoot: URL, defaultRoot: URL? = nil,
                                         secondary: Bool = UserDefaults.standard.bool(forKey: "NativeAgentSecondaryInstall")) -> URL {
        bridgeConfigRoot(dataRoot: dataRoot, defaultRoot: defaultRoot, secondary: secondary)
            .appendingPathComponent("claude-bridge", isDirectory: true)
    }
    public func ownsChromeManifest(_ manifest: [String: Any]) -> Bool {
        manifest["nativeagent_bundle_id"] as? String == bundleIdentifier
    }

    public static let publicReleaseDataMarker = "public_release_data_root.json"
    private static let publicReleaseMarkerVersion: Int64 = 1

    package enum PublicReleaseMarker {
        case inPlace
        case earlierFirstRun(backupPath: String?)
    }

    package static func publicReleaseMarkerPath(in root: URL) -> URL {
        root.appendingPathComponent("install", isDirectory: true).appendingPathComponent(publicReleaseDataMarker)
    }

    package static func readPublicReleaseMarker(at path: URL) throws -> PublicReleaseMarker? {
        var info = stat()
        if unsafe lstat(path.path, &info) != 0 {
            guard errno == ENOENT else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            return nil
        }
        guard info.st_mode & S_IFMT == S_IFREG,
              case .object(let fields) = try JSONValue.parse(Data(contentsOf: path)),
              fields["markerVersion"] == .int(publicReleaseMarkerVersion) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        switch fields["reason"] {
        case .string("public_release_marker_written_in_place")?:
            return .inPlace
        case .string("public_release_blank_slate_first_run")?:
            if let backup = fields["backupPath"] {
                guard case .string(let path) = backup, !path.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                return .earlierFirstRun(backupPath: path)
            }
            return .earlierFirstRun(backupPath: nil)
        default:
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    public static func allowsLoginItem(bundlePath: String, homeDirectory: String = NSHomeDirectory()) -> Bool {
        let path = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
        let userApplications = URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("Applications", isDirectory: true).standardizedFileURL.path
        return ["/Applications", userApplications].contains { NativeAgentWorkspaceRoot.relativePath(path, under: $0)?.isEmpty == false }
    }

    public static func isPassing(bundle: URL) -> Bool {
        bundle.path.contains("/AppTranslocation/") || (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
    }

    public enum PublicReleaseDataRootPreparationResult: Sendable {
        case notNeeded
        case prepared(String)
        case markerUnreadable(String)
        case failed(String)
    }

    @discardableResult
    public static func preparePublicReleaseDataRootIfNeeded() -> PublicReleaseDataRootPreparationResult {
        let fm = FileManager.default
        guard (ProcessInfo.processInfo.environment["NATIVE_AGENT_DATA_ROOT"] ?? "").isEmpty else { return .notNeeded }
        guard isPublicReleaseBundle else { return .notNeeded }

        let support = applicationSupportDataRoot().standardizedFileURL
        let root = defaultDataRoot().standardizedFileURL
        guard root.path == support.path else { return .notNeeded }

        let marker = publicReleaseMarkerPath(in: root)
        do {
            if try readPublicReleaseMarker(at: marker) != nil { return .notNeeded }
        } catch {
            return .markerUnreadable("Public-release install marker at \(marker.path) could not be read: \(error.localizedDescription)")
        }
        do {
            try fm.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            var payload: [String: Any] = [
                "markerVersion": publicReleaseMarkerVersion,
                "channel": "public-release",
                "createdAt": NativeTimestampFormat.plainZulu(Date()),
                "reason": "public_release_marker_written_in_place",
                "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
                "bundleVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                "bundleShortVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            ]
            if let resourcesURL = Bundle.main.resourceURL,
               let buildSHA = try? String(
                contentsOf: resourcesURL.appendingPathComponent("VERSION_SHA"),
                encoding: .utf8
               ).trimmingCharacters(in: .whitespacesAndNewlines),
               !buildSHA.isEmpty {
                payload["buildSHA"] = buildSHA
            }
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: marker, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)

            let message = "[paths] public release marker written in place at \(root.path); existing data retained"
            print(message)
            return .prepared(message)
        } catch {
            let message = "[paths] public release marker could not be prepared at \(marker.path): \(error.localizedDescription)"
            print(message)
            return .failed(message)
        }
    }

    public static let isPublicReleaseBundle: Bool = {
        let fm = FileManager.default
        guard Bundle.main.bundleIdentifier == canonicalPublicBundleIdentifier,
              let resourcesURL = Bundle.main.resourceURL else { return false }
        if fm.fileExists(atPath: resourcesURL.appendingPathComponent("REPO_PATH").path) {
            return false
        }
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        return fm.fileExists(atPath: resourcesURL.appendingPathComponent("VERSION").path)
    }()
}
