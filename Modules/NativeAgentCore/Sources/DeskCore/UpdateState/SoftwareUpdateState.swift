import Foundation
import NativeAgentShared
// Blueprint: | `SoftwareUpdateState.swift` | checked update-notice persistence by offered build: absent, available, stale or byte-preserved unreadable evidence |

public enum SoftwareUpdateState {
    public enum Unavailability: Equatable, Sendable {
        case feedNotPublished
        case notConfigured

        public var message: String { "Automatic updates aren’t available in this build." }

        public var detail: String {
            switch self {
            case .feedNotPublished:
                return SoftwareUpdateSettingsFace.Unavailability.feedNotPublished.detail
            case .notConfigured:
                return SoftwareUpdateSettingsFace.Unavailability.notConfigured.detail
            }
        }
    }

    private struct PersistedNotice: Codable, Equatable, Sendable {
        static let schemaVersion = 2
        var schemaVersion: Int
        var availableVersion: String
        var availableBuild: String?
        var feedURL: String
        var publicKey: String
    }

    public static let persistedNoticeKey = "NativeAgent.updateNotice.v1"

    public enum NoticeState: Equatable, Sendable {
        case absent
        case available(String)
        case stale
        case unreadable(String)
    }

    public static func resolveUnavailability(info: [String: Any]) -> Unavailability? {
        let feedURL = (info["SUFeedURL"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let publicKey = (info["SUPublicEDKey"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: feedURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host?.lowercased(),
              !Self.placeholderHosts.contains(host)
        else {
            return .notConfigured
        }
        guard !publicKey.isEmpty,
              !publicKey.contains("$"),
              let decodedKey = Data(base64Encoded: publicKey),
              decodedKey.count == 32
        else {
            return .notConfigured
        }
        guard (info["NativeAgentUpdateFeedPublished"] as? Bool) == true else {
            return .feedNotPublished
        }
        return nil
    }

    @MainActor private static func persistedNotice(
        availableVersion: String,
        availableBuild: String,
        info: [String: Any],
        isNewer: @MainActor (String, String) -> Bool
    ) -> PersistedNotice? {
        let offered = availableVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let build = availableBuild.trimmingCharacters(in: .whitespacesAndNewlines)
        guard resolveUnavailability(info: info) == nil,
              let context = updateContext(info: info),
              !offered.isEmpty, !build.isEmpty,
              isNewer(build, context.installedBuild)
        else { return nil }
        return PersistedNotice(
            schemaVersion: PersistedNotice.schemaVersion,
            availableVersion: offered,
            availableBuild: build,
            feedURL: context.feedURL,
            publicKey: context.publicKey
        )
    }

    private static func label(_ notice: PersistedNotice, installedVersion: String, build: String) -> String {
        notice.availableVersion == installedVersion ? "\(notice.availableVersion) (build \(build))" : notice.availableVersion
    }

    private static func updateContext(
        info: [String: Any]
    ) -> (installedVersion: String, installedBuild: String, feedURL: String, publicKey: String)? {
        let installed = (info["CFBundleShortVersionString"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let installedBuild = (info["CFBundleVersion"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let feed = (info["SUFeedURL"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let key = (info["SUPublicEDKey"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !installed.isEmpty, !installedBuild.isEmpty, !feed.isEmpty, !key.isEmpty else { return nil }
        return (installed, installedBuild, feed, key)
    }

    @MainActor public static func restoreNotice(
        info: [String: Any],
        isNewer: @MainActor (String, String) -> Bool
    ) async -> NoticeState {
        let reading = await readNotice()
        let notice: PersistedNotice
        switch reading {
        case .absent: return .absent
        case .unreadable(let issue): return .unreadable(issue)
        case .legacy:
            await eraseNotice()
            return .stale
        case .notice(let saved): notice = saved
        }
        guard resolveUnavailability(info: info) == nil,
              let context = updateContext(info: info),
              notice.feedURL == context.feedURL,
              notice.publicKey == context.publicKey,
              let build = notice.availableBuild,
              isNewer(build, context.installedBuild) else {
            await eraseNotice()
            return .stale
        }
        return .available(label(notice, installedVersion: context.installedVersion, build: build))
    }

    private enum NoticeReading: Sendable {
        case absent
        case notice(PersistedNotice)
        case legacy
        case unreadable(String)
    }

    @concurrent private static func readNotice() async -> NoticeReading {
        guard let value = UserDefaults.standard.object(forKey: persistedNoticeKey) else { return .absent }
        guard let data = value as? Data else {
            return .unreadable("Saved update notice has the wrong preference type; preserved unchanged. Run Check for Updates to obtain fresh evidence.")
        }
        let notice: PersistedNotice
        do { notice = try JSONDecoder().decode(PersistedNotice.self, from: data) }
        catch {
            return .unreadable(
                "Saved update notice could not be read: \(error.localizedDescription) Preserved unchanged. Run Check for Updates to obtain fresh evidence.")
        }
        if notice.schemaVersion == 1 { return .legacy }
        guard notice.schemaVersion == PersistedNotice.schemaVersion,
              notice.availableBuild?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              !notice.availableVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: notice.feedURL), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              let key = Data(base64Encoded: notice.publicKey), key.count == 32 else {
            return .unreadable(
                "Saved update notice has an unsupported or incomplete shape; preserved unchanged. Run Check for Updates to obtain fresh evidence.")
        }
        return .notice(notice)
    }

    @MainActor public static func storeNotice(
        _ offer: (version: String, build: String)?, info: [String: Any],
        isNewer: @MainActor (String, String) -> Bool
    ) async -> NoticeState {
        guard let offer else {
            await eraseNotice()
            return .absent
        }
        guard let notice = persistedNotice(availableVersion: offer.version, availableBuild: offer.build, info: info, isNewer: isNewer),
              let context = updateContext(info: info) else {
            await eraseNotice()
            return .stale
        }
        return await writeNotice(notice, label: label(notice, installedVersion: context.installedVersion, build: notice.availableBuild ?? offer.build))
    }

    @concurrent private static func writeNotice(_ notice: PersistedNotice, label: String) async -> NoticeState {
        do {
            let preferences = UserDefaults.standard
            let data = try JSONEncoder().encode(notice)
            if preferences.data(forKey: persistedNoticeKey) != data { preferences.set(data, forKey: persistedNoticeKey) }
            return .available(label)
        } catch {
            return .unreadable("Update notice could not be saved: \(error.localizedDescription) Previous evidence preserved.")
        }
    }

    @concurrent private static func eraseNotice() async {
        let preferences = UserDefaults.standard
        if preferences.object(forKey: persistedNoticeKey) != nil { preferences.removeObject(forKey: persistedNoticeKey) }
    }

    private static let placeholderHosts: Set<String> = [
        "example.com", "www.example.com", "example.org", "example.net", "localhost",
    ]
}
