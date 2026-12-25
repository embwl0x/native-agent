import DeskCore
import Foundation
import MacNerves
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TrustChange.swift` | What a change to the saved policy would do, from the policy in force before it and the one its own writer's patch would leave (`TrustCenter.policy(after:on:)`): the standing it makes, what comes on, what a saved switch brings back, what goes off, what stays off when the standing changes, what starts asking differently and how far files reach; the words of every question Trust asks about standing, Mac control and its kinds |

struct TrustChange {
    let center: TrustCenter
    let saved: [String: JSONValue]
    let before: TrustPolicy
    let activity: ActivityPolicy?

    func keeps(_ field: MacControlPolicyWireSnapshot.CodingKeys) -> Bool? {
        saved["macControlPolicy"]?.objectValue?[field.rawValue]?.boolValue
    }

    func question(_ asks: String, _ patch: [String: Any], standing: Bool = true) throws -> String {
        let after = try center.policy(after: patch.mapValues { JSONValue(fromFoundation: $0) }, on: saved)
        let changes = lines(before, after, standing: standing)
        let none = TrustAccessModeCapabilityCatalog.fullMacGrantIsActive(after) ? "Full Mac decides this until you change my standing."
            : "Nothing I may do changes."
        return asks + "\n\n" + (changes.isEmpty ? none : changes.joined(separator: "\n"))
    }

    private func lines(_ before: TrustPolicy, _ after: TrustPolicy, standing: Bool) -> [String] {
        var lines: [String] = []
        let made = Self.standing(after), previous = Self.standing(before)
        if standing, made != previous { lines.append("My standing becomes " + (made ?? "a custom one") + ".") }
        let switches = zip(held(before), held(after))
        let moved = switches.filter { $0.0.on != $0.1.on }
        func say(_ words: String, _ names: [String]) {
            if !names.isEmpty { lines.append(words + ": " + names.joined(separator: "; ") + ".") }
        }
        say("Comes on", moved.filter { $0.1.on && !$0.0.kept }.map { $0.0.name })
        say("Comes back, as you had it saved", moved.filter { $0.1.on && $0.0.kept }.map { $0.0.name })
        say("Goes off", moved.filter { !$0.1.on }.map { $0.0.name })
        if made != previous {
            say("Stays off", switches.filter { !$0.0.on && !$0.1.on }.map { $0.0.name })
        }
        let (old, new) = (TrustAccessModeCapabilityCatalog.posture(before), TrustAccessModeCapabilityCatalog.posture(after))
        let verdicts = PermissionLaw.Act.allCases.map { (title: TrustLockCard.words($0).title, was: PermissionLaw.verdict($0, posture: old),
                                                         now: PermissionLaw.verdict($0, posture: new)) }.filter { $0.was != $0.now }
        say("I stop asking you first", verdicts.filter { $0.now == .auto }.map(\.title))
        say("I ask you first from now on", verdicts.filter { $0.now == .confirm && $0.was == .auto }.map(\.title))
        say("Not open to me now, I can ask you for it", verdicts.filter { $0.now == .confirm && $0.was == .blocked }.map(\.title))
        say("No longer open to me", verdicts.filter { $0.now == .blocked }.map(\.title))
        let reach = TrustGuardrailSummary.fileReach(after)
        if reach != TrustGuardrailSummary.fileReach(before) { lines.append("Files: " + reach) }
        return lines
    }

    private static func standing(_ policy: TrustPolicy) -> String? {
        MobileTrustAction.Preset.matching(policy: policy, accessMode: TrustAccessModeCapabilityCatalog.agentAccessMode(from: policy))?.title
    }

    private struct Held { let name: String; let on: Bool; let kept: Bool }

    private func held(_ policy: TrustPolicy) -> [Held] {
        let full = TrustAccessModeCapabilityCatalog.fullMacGrantIsActive(policy)
        let kept = policy.macControlPolicy ?? .init(), mac = TrustAccessModeCapabilityCatalog.effectiveMacControlPolicy(policy) ?? kept
        let chrome = policy.chromeControlPolicy?.enabled == true
        var held: [Held] = [Held(name: "Mac control", on: mac.enabled, kept: kept.enabled)]
        for (now, own) in zip(Self.macKinds(mac), Self.macKinds(kept)) { held.append(Held(name: now.name, on: mac.enabled && now.on, kept: own.on)) }
        held.append(Held(name: "Chrome control", on: full || chrome, kept: chrome))
        held.append(Held(name: "Working unattended", on: full || policy.enableAutonomy, kept: policy.enableAutonomy))
        held.append(Held(name: "Developer mode", on: policy.developerMode, kept: policy.developerMode))
        held.append(Held(name: "A backup before I change a file", on: TrustCenter.requiresBackupBeforeWrite(policy), kept: false))
        if let activity {
            held.append(Held(name: "Answers from activity history", on: activity.captureEnabled && (full || activity.allowModelAccess),
                             kept: activity.allowModelAccess))
        }
        return held
    }

    static func macKinds(_ mac: MacControlPolicyWireSnapshot)
        -> [(id: String?, field: MacControlPolicyWireSnapshot.CodingKeys, name: String, on: Bool)] {
        [("notifications", .notificationsAllowed, "Notifications", mac.notificationsAllowed),
         ("spotlight", .spotlightAllowed, "Spotlight search", mac.spotlightAllowed),
         ("file_ops", .fileOpsAllowed, "File operations", mac.fileOpsAllowed),
         ("accessibility", .accessibilityAllowed, "Clicking, typing and reading apps", mac.accessibilityAllowed),
         ("applescript", .applesScriptAllowed, "AppleScript", mac.applesScriptAllowed),
         ("jxa", .jxaAllowed, "JavaScript for Automation", mac.jxaAllowed),
         ("shell", .shellAllowed, "Shell commands", mac.shellAllowed),
         ("remote_from_iphone", .remoteFromIosAllowed, "iPhone remote control", mac.remoteFromIosAllowed),
         (nil, .shortcutsAllowed, "Shortcuts", mac.shortcutsAllowed),
         (nil, .systemControlAllowed, "System control", mac.systemControlAllowed)]
    }
}
