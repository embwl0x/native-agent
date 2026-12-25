import Foundation
import NativeAgentShared
import DeskCore
// Blueprint: | `TrustFaceGuardrails.swift` | Policy-derived guardrail rows (an attention mark on Full Mac file reach and on writing without a backup) and the lock rows read from `PermissionLaw` and levers for Trust’s shared face |

enum TrustGuardrailSummary {
    static func rows(policy: TrustPolicy, accessMode: String) -> [PartFace.Row] {
        let state = TrustAccessModeCapabilityCatalog.fileChangeState(policy, accessMode: accessMode)
        let mode = state == .unavailable ? "read_only"
            : state == .fullMac ? "full"
            : TrustAccessModeCapabilityCatalog.normalizedMode(accessMode)
        let reach = switch mode {
        case "read_only": "Reads only"
        case "workspace": "Your workspace folders"
        default: "Reads anywhere, writes in workspaces"
        }
        let backup = TrustCenter.requiresBackupBeforeWrite(policy)
        return [
            .init(id: "guardrail.files", title: "Files I can reach", detail: fileReach(policy), value: mode == "full" ? nil : reach, tone: mode == "full" ? .attention : nil),
            .init(id: "guardrail.backups", title: "If I get something wrong",
                detail: backup ? "Before an allowed file write, a backup is required so you can restore the previous version."
                    : "Allowed file writes do not require a backup. Choosing a standing turns the backup back on.",
                tone: backup ? nil : .attention),
        ]
    }

    static func fileReach(_ policy: TrustPolicy) -> String {
        let accessMode = TrustAccessModeCapabilityCatalog.agentAccessMode(from: policy)
        let state = TrustAccessModeCapabilityCatalog.fileChangeState(policy, accessMode: accessMode)
        if state == .unavailable {
            return "I can read the files and folders you point me at."
        }
        if state == .fullMac || TrustAccessModeCapabilityCatalog.normalizedMode(accessMode) == "full" {
            return "I can reach files anywhere on this Mac, inside and outside your workspaces. "
                + "macOS still asks separately for access to protected folders."
        }
        let head = TrustAccessModeCapabilityCatalog.normalizedMode(accessMode) == "workspace"
            ? "I can reach files in your workspace folders"
            : "I can read files you point me at and change files in your workspace folders"
        switch policy.filePolicy?.outsideWorkspaceDefault ?? "deny" {
        case "allow": return head + ", and files outside them too."
        case "ask": return head + "; files outside them need your approval."
        default: return head + ". Files outside them are off limits."
        }
    }

    static func macControl(_ policy: TrustPolicy) -> (value: String, detail: String) {
        guard let mac = TrustAccessModeCapabilityCatalog.effectiveMacControlPolicy(policy), mac.enabled else {
            return ("Off", "Mac control is off: app automation, terminal commands, and clicking are not available.")
        }
        let granted = TrustAccessModeCapabilityCatalog.grantedMacCategories(mac)
        guard !granted.isEmpty else {
            return ("On, nothing granted", "Mac control is switched on but no category is allowed yet, so nothing runs.")
        }
        return ("On", "\(sentenceList(granted)).\nYour access mode decides when I ask; file limits and tool permissions still apply.")
    }

    static func sentenceList(_ names: [String]) -> String {
        names.enumerated().map { index, name in
            guard index > 0, !["Mac", "Shortcuts", "Spotlight"].contains(where: name.hasPrefix) else { return name }
            return name.prefix(1).lowercased() + name.dropFirst()
        }.joined(separator: ", ")
    }
}

enum TrustLockCard {
    static func rows(posture: PermissionPosture, levers: Result<[(name: String, asks: Bool)], Error>) -> [PartFace.Row] {
        var locked: [PartFace.Row] = [], runs: [PartFace.Row] = [], out: [PartFace.Row] = []
        for act in PermissionLaw.Act.allCases {
            let level = PermissionLaw.verdict(act, posture: posture)
            let (title, written) = words(act)
            var detail = written, tone: PartFace.Tone? = nil
            if act == .lever {
                switch levers {
                case .success(let levers): detail = (level == .confirm ? leverTruth + " " : "") + list(levers.filter { $0.asks }.map { $0.name })
                case .failure(let error):
                    detail = "What is yours to decide could not be read: " + error.localizedDescription
                    tone = .failed
                }
            }
            func row(_ value: String) -> PartFace.Row {
                .init(id: "lock." + act.rawValue, title: title, detail: detail, value: value, tone: tone)
            }
            switch level {
            case .confirm: locked.append(row("I ask you first"))
            case .auto: runs.append(row("I don't ask first"))
            case .blocked: out.append(row("Not available"))
            }
        }
        let onlyYours = ((try? levers.get()) ?? []).filter { !$0.asks }.map { $0.name }
        let only: [PartFace.Row] = onlyYours.isEmpty ? [] : [.init(id: "lock.only_you", title: "Only you can do these", detail: list(onlyYours))]
        let fold = locked.isEmpty ? "Nothing asks you first" : "Nothing else asks you first"
        return locked + [PartFace.Row(id: "lock.rest", title: fold, detail: posture == .fullMac ? fullMacCases : caseByCase, rows: runs + out + only)]
    }

    static let leverTruth = "When you ask me for one of these, I do it. When it's my own idea, I ask you first:"

    static let fullMacCases = "What can still ask: another agent you haven't trusted, when it steers me, brings me an ability or reaches past the job I gave it; "
        + "a request I can't confirm is from you; a chat with File access on Workspace; and a lesson I'd add to who I am."

    static let caseByCase = "A few things can still ask case by case: a request from another device, chat or agent; a change that widens "
        + "my own limits, such as turning an app's Read or Write switch on, unless you asked me for it; "
        + "and keeping an ability, my turn "
        + "program included."

    private static func list(_ names: [String]) -> String {
        guard let first = names.first else { return "" }
        return ([first] + names.dropFirst().map { $0.prefix(1).lowercased() + $0.dropFirst() }).joined(separator: ", ") + "."
    }

    static func words(_ act: PermissionLaw.Act) -> (title: String, detail: String) {
        switch act {
        case .send:
            ("Sending things to other people", "Mail, messages, replies in your conversations, and messages to other agents. "
                + "Whether I can send through an app at all is that app's own Write switch.")
        case .delete:
            ("Deleting for good", "Deleting files, contacts, events or reminders, commands that cannot be undone, and resetting macOS privacy grants. "
                + "Moving something to the Trash is a change, not this.")
        case .change:
            ("Changing things on your side", "Your files and apps, controlling your Mac, terminal commands and other machines. "
                + "What I can reach at all is under Standing.")
        case .lever:
            ("Changing what is yours to decide", "")
        case .own:
            ("Working in my own space", "My memory and notes, and the workspace folders you gave me.")
        case .read:
            ("Reading and looking things up", "Files, the web and your apps, wherever I can reach and you have let me read.")
        }
    }
}
