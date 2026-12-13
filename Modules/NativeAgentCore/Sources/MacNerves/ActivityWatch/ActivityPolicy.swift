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

    public static var alwaysExcludedBundleIDs: Set<String> {
        var ids: Set<String> = [
            "com.apple.loginwindow",
            ActivityPolicy.selfProcessBundleID,
        ]
        if let host = Bundle.main.bundleIdentifier, !host.isEmpty {
            ids.insert(host)
        }
        for app in NSWorkspace.shared.runningApplications where PersonOnlyWindows.isOwnProcess(app.processIdentifier) {
            if let bundle = app.bundleIdentifier { ids.insert(bundle) }
        }
        return ids
    }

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
        effectiveExcludedBundleIDs.contains(bundleID)
    }

    public func allowsCapture(bundleID: String) -> Bool {
        captureEnabled && !isExcluded(bundleID: bundleID)
    }

    public func allowsTitleCapture(bundleID: String) -> Bool {
        guard allowsCapture(bundleID: bundleID) else { return false }
        guard !appNameOnlyMode, captureTitles else { return false }
        if ActivityPolicy.browserBundleIDs.contains(bundleID) {
            return browserTitlesEnabled
        }
        return true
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
