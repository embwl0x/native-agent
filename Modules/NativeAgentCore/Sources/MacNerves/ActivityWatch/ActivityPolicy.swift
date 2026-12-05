import AppKit
import Foundation
import NativeAgentCore
// Blueprint: | `ActivityPolicy.swift` | Activity capture consent, exclusions and title policy |

public struct ActivityPolicy: Sendable, Codable, Equatable {
    public var captureEnabled: Bool
    /// Title redaction catches shaped secrets, not all private content; title capture defaults off.
    public var captureTitles: Bool
    /// Browser titles need separate opt-in because AX cannot reliably identify private browsing.
    public var browserTitlesEnabled: Bool
    public var appNameOnlyMode: Bool
    /// Local capture does not imply consent to send activity history to a model.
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

    /// Resolve the host identity at runtime so every build excludes itself.
    public static var alwaysExcludedBundleIDs: Set<String> {
        var ids: Set<String> = [
            "com.apple.loginwindow",             // a lock signal, never a span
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

    /// Refused identities use this always-excluded sentinel to close the prior
    /// span without opening another or reading AX content.
    public static let selfProcessBundleID = "nativeagent.activity-watch.self"

    /// Use bundle ids: app names can be spoofed to bypass the browser-title gate.
    public static let browserBundleIDs = MacChromiumAccessibility.chromiumBrowserBundles.union([
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
    ])

    /// Credential, health and finance defaults exclude the whole app: no title,
    /// app name or row. Title redaction alone cannot protect private content.
    public static let defaultExcludedBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.bitwarden.desktop",
        "com.lastpass.LastPass",
        "com.lastpass.lastpassmacdesktop",
        "com.dashlane.Dashlane",
        "in.sinew.Enpass-Desktop",
        "org.keepassxc.keepassxc",
        "com.apple.systempreferences", // Account panes contain private content.
        "com.apple.Health",
        "com.apple.MobileSMS", // Two-factor codes arrive here.
        "com.apple.stocks",
        "com.apple.Wallet",
        "com.intuit.identity.mint",
        "com.quicken.Quicken",
        "com.ynab.YNAB",
        "com.coinbase.Coinbase",
    ]


    public var effectiveExcludedBundleIDs: Set<String> {
        excludedBundleIDs.union(ActivityPolicy.alwaysExcludedBundleIDs)
    }

    /// Gate before AX: even a discarded read exposes excluded content.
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
