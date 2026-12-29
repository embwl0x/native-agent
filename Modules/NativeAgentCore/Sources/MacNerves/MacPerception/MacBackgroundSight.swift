import Foundation
import NativeAgentShared
import NativeAgentCore

// Blueprint: | `MacBackgroundSight.swift` | `MacBackgroundSight.resolve`: Exact identities precede partial names; preserve ambiguity and source failures; `names`: what an exact app name is; `choice`: ambiguous candidates by name and bundle id; `isSelf`: whether a name is NativeAgent's exactly |

public enum MacBackgroundSight {
    public enum Resolution: Sendable, Equatable {
        case matched(MacAXAppInfo)
        case notRunning(candidates: [String])
        case ambiguous([MacAXAppInfo])
        case indexUnavailable
        case selfProcess

        var failureCode: String? {
            switch self {
            case .matched: return nil
            case .selfProcess: return "self_inspection_refused"
            case .ambiguous: return "app_ambiguous"
            case .notRunning: return "app_not_running"
            case .indexUnavailable: return "app_index_unavailable"
            }
        }
    }

    public static let maxCandidates = 40

    public static func resolve(_ name: String, among apps: [MacAXAppInfo]) -> Resolution {
        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else {
            return .notRunning(candidates: candidateNames(apps))
        }
        let bare = needle.hasSuffix(".app") && needle != ".app" ? String(needle.dropLast(4)) : needle

        func squashed(_ text: String) -> String { TextNormalization.trimmedLowercased(text).filter { $0.isLetter || $0.isNumber } }
        let flat = squashed(bare)
        func resolution(_ hits: [MacAXAppInfo]) -> Resolution? {
            let dockApps = hits.filter(\.isDockApp)
            let preferred = dockApps.isEmpty ? hits : dockApps
            guard let first = preferred.first else { return nil }
            if preferred.contains(where: { PersonOnlyWindows.isOwnProcess($0.processIdentifier) }) { return .selfProcess }
            if Set(preferred.map(\.processIdentifier)).count > 1 {
                return .ambiguous(preferred)
            }
            return .matched(first)
        }
        if needle != bare, let exact = resolution(apps.filter {
            TextNormalization.trimmedLowercased($0.bundleIdentifier ?? "") == needle
        }) { return exact }
        if let exact = resolution(apps.filter {
            TextNormalization.trimmedLowercased($0.name) == bare || TextNormalization.trimmedLowercased($0.bundleIdentifier ?? "") == bare
        }) { return exact }
        guard let indexed = MacAppIndex.shared.readyApps() else { return .indexUnavailable }
        if indexed.contains(where: {
            $0.installationUncertain && (
                TextNormalization.trimmedLowercased($0.bundleID ?? "") == needle || TextNormalization.trimmedLowercased($0.name) == bare
                || TextNormalization.trimmedLowercased($0.url.deletingPathExtension().lastPathComponent) == bare
                || squashed($0.name) == flat || squashed($0.url.deletingPathExtension().lastPathComponent) == flat)
        }) { return .indexUnavailable }
        let installed = MacAppIndex.installed(indexed)
        let exact = installed.filter {
            TextNormalization.trimmedLowercased($0.bundleID ?? "") == needle || TextNormalization.trimmedLowercased($0.name) == bare
                || TextNormalization.trimmedLowercased($0.url.deletingPathExtension().lastPathComponent) == bare
        }
        let known = exact.isEmpty ? installed.filter {
            squashed($0.name) == flat || squashed($0.url.deletingPathExtension().lastPathComponent) == flat
        } : exact
        if !known.isEmpty {
            let bundles = Set(known.compactMap { $0.bundleID?.lowercased() })
            return resolution(apps.filter { bundles.contains(TextNormalization.trimmedLowercased($0.bundleIdentifier ?? "")) })
                ?? .notRunning(candidates: candidateNames(apps))
        }
        let passes: [(MacAXAppInfo) -> Bool] = [
            { TextNormalization.trimmedLowercased($0.name).hasPrefix(bare) },
            { TextNormalization.trimmedLowercased($0.name).contains(bare) },
            { TextNormalization.trimmedLowercased($0.bundleIdentifier ?? "").contains(bare) },
            { !flat.isEmpty && (squashed($0.name) == flat || squashed($0.bundleIdentifier ?? "").contains(flat)) },
        ]
        for pass in passes {
            if let match = resolution(apps.filter { $0.isDockApp && pass($0) }) { return match }
        }
        return .notRunning(candidates: candidateNames(apps))
    }

    public static func isSelf(_ name: String) -> Bool {
        defaultMacAXElementSource().runningApps().contains {
            PersonOnlyWindows.isOwnProcess($0.processIdentifier) && names(name, name: $0.name, bundleIdentifier: $0.bundleIdentifier)
        }
    }

    static func candidateNames(_ apps: [MacAXAppInfo]) -> [String] {
        let names = Set(apps.filter { $0.isDockApp && !PersonOnlyWindows.isOwnProcess($0.processIdentifier) }.map(\.name))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        guard names.count > maxCandidates else { return names }
        return Array(names.prefix(maxCandidates)) + ["and \(names.count - maxCandidates) more"]
    }

    public static func names(_ requested: String, name: String?, bundleIdentifier: String?) -> Bool {
        let asked = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        return [name, bundleIdentifier].contains { $0?.caseInsensitiveCompare(asked) == .orderedSame }
    }

    static func choice(among apps: [MacAXAppInfo]) -> String {
        let listed = apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { "\($0.name) (\($0.bundleIdentifier ?? "no bundle id"))" }
        let shown = listed.count > maxCandidates ? Array(listed.prefix(maxCandidates)) + ["and \(listed.count - maxCandidates) more"] : listed
        let bundles = apps.compactMap { $0.bundleIdentifier?.lowercased() }
        let distinct = bundles.count == apps.count && Set(bundles).count == apps.count
        return shown.joined(separator: ", ")
            + (distinct ? ". Name the one you mean by its bundle id." : ". Some of them share a bundle id or have none, so no name tells those apart.")
    }

    public static func words(for resolution: Resolution, requested name: String) -> String? {
        switch resolution {
        case .matched:
            return nil
        case .indexUnavailable:
            return "The installed-app index is not ready or the matching app's classification is unavailable, so I can't resolve \"\(name)\" without guessing. "
                + "Use the running app's exact name or bundle identifier, or try again once Spotlight has gathered the apps."
        case .selfProcess:
            return "\"\(name)\" is NativeAgent itself: its controls are the user's to press. mac.look app:\"NativeAgent\" shows its windows; "
                + "app (desk.read, mind.inner_state, agent.introspect) reads my own state."
        case .notRunning(let candidates):
            guard !candidates.isEmpty else {
                return "Nothing called \"\(name)\" is running, so there is no window of it to read."
            }
            return "Nothing called \"\(name)\" is running. What is running: "
                + candidates.joined(separator: ", ") + "."
        case .ambiguous(let apps):
            return "\"\(name)\" matches more than one running app: " + choice(among: apps)
        }
    }
}
