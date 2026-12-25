import AppKit
import Foundation
import NativeAgentCore
// Blueprint: | `ActivityPolicy.swift` | Activity capture consent, exclusions and title policy |

public struct ActivityPolicy: Sendable, Codable, Equatable {
    public var captureEnabled: Bool
    public var captureTitles: Bool
    public var browserTitlesEnabled: Bool
    public var appNameOnlyMode: Bool
    public var allowModelAccess: Bool
    public var excludedBundleIDs: Set<String>
    public var retentionDays: Int

    public init(
        captureEnabled: Bool = false,
        captureTitles: Bool = false,
        browserTitlesEnabled: Bool = false,
        appNameOnlyMode: Bool = false,
        allowModelAccess: Bool = false,
        excludedBundleIDs: Set<String> = ActivityPolicy.defaultExcludedBundleIDs,
        retentionDays: Int = ActivityPolicy.defaultRetentionDays
    ) {
        self.captureEnabled = captureEnabled
        self.captureTitles = captureTitles
        self.browserTitlesEnabled = browserTitlesEnabled
        self.appNameOnlyMode = appNameOnlyMode
        self.allowModelAccess = allowModelAccess
        self.excludedBundleIDs = excludedBundleIDs
        self.retentionDays = retentionDays
    }


    public static let defaultRetentionDays = 30

    public static let alwaysExcludedBundleIDs: Set<String> = {
        let window = Bundle(url: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NativeAgentFace.app"))
        let own = [Bundle.main.bundleIdentifier, window?.bundleIdentifier].compactMap { $0 }.filter { !$0.isEmpty }
        return Set(["com.apple.loginwindow", selfProcessBundleID] + own)
    }()

    public static let selfProcessBundleID = "nativeagent.activity-watch.self"

    public static let browserBundleIDs = MacChromiumAccessibility.chromiumBrowserBundles.union([
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
    ])

    public static let defaultExcludedBundleIDs = MacAXQuery.credentialAppBundleIDs.union([
        "com.apple.systempreferences",
        "com.apple.Health",
        "com.apple.MobileSMS",
        "com.apple.stocks",
        "com.apple.Wallet",
        "com.intuit.identity.mint",
        "com.quicken.Quicken",
        "com.ynab.YNAB",
        "com.coinbase.Coinbase",
    ])


    public var effectiveExcludedBundleIDs: Set<String> {
        excludedBundleIDs.union(ActivityPolicy.alwaysExcludedBundleIDs)
    }

    public func isExcluded(bundleID: String) -> Bool {
        excludedBundleIDs.contains(bundleID) || Self.alwaysExcludedBundleIDs.contains(bundleID)
    }

    public func allowsCapture(bundleID: String) -> Bool {
        captureEnabled && !isExcluded(bundleID: bundleID)
    }

    struct TitleFilter: Sendable {
        private lazy var webHandlers: Set<String> = {
            let links = ["https://example.org", "http://example.org"].compactMap { URL(string: $0) }
            return Set(links.flatMap { NSWorkspace.shared.urlsForApplications(toOpen: $0) }
                .compactMap { Bundle(url: $0)?.bundleIdentifier })
        }()

        mutating func allows(_ bundleID: String, under policy: ActivityPolicy) -> Bool {
            guard policy.allowsCapture(bundleID: bundleID), !policy.appNameOnlyMode, policy.captureTitles else { return false }
            return policy.browserTitlesEnabled || !(ActivityPolicy.browserBundleIDs.contains(bundleID) || webHandlers.contains(bundleID))
        }
    }
}

extension ActivityPolicy {
    public enum TitleCapture: Hashable, CaseIterable {
        case appNamesOnly, windowTitles, windowAndBrowserTitles

        public init(policy: ActivityPolicy) {
            if policy.appNameOnlyMode || !policy.captureTitles {
                self = .appNamesOnly
            } else {
                self = policy.browserTitlesEnabled ? .windowAndBrowserTitles : .windowTitles
            }
        }

        public func applied(to policy: ActivityPolicy) -> ActivityPolicy {
            var next = policy
            next.appNameOnlyMode = self == .appNamesOnly
            next.captureTitles = self != .appNamesOnly
            next.browserTitlesEnabled = self == .windowAndBrowserTitles
            return next
        }

    }
}
