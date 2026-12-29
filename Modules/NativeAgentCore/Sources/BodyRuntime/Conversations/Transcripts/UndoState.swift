import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `UndoState.swift` | Live owner checks shared by a change's line, its press and a named undo through the door |

extension UndoStep {
    func settingEvidence() throws -> (value: JSONValue, policy: [String: JSONValue]?) {
        let original = try JSONValue.parse(Data(before.utf8))
        if let fields = original.objectValue, let value = fields["setting_value"], fields["saved_before"] != nil {
            return (value, fields)
        }
        return (original, nil)
    }
}

enum UndoState: Sendable {
    case ready([String: JSONValue])
    case another(String, [String: JSONValue])
    case back(String?)
    case unavailable(String)

    @MainActor static func read(_ step: UndoStep, root: URL, host: (any QuietToolHost)?) async -> Self {
        guard step.action == "setting.set" else { return await local(step, root: root) }
        do {
            guard let host, let setting = try await SettingsActions.setting(id: step.subject, host: host),
                  setting.id == step.subject, setting.write != nil, !setting.readsAnotherDevice else {
                return .unavailable("I can't check that setting here.")
            }
            let value = try await setting.read(host)
            let (old, policy) = try step.settingEvidence()
            if let fields = policy {
                guard let before = fields["saved_before"]?.objectValue, let after = fields["saved_after"]?.objectValue else {
                    return .unavailable("I can't verify that Trust change.")
                }
                let current = try await policyFields(after, root: root)
                let access: JSONValue? = step.subject == "trust.preset" ? .string(host.chatFileAccess) : nil
                if current == before, access == fields["chat_access_before"] { return .back(nil) }
                guard current == after, access == fields["chat_access_after"] else { return .unavailable("Trust changed again.") }
            } else if value == old { return .back(nil) }
            guard try value == JSONValue.parse(Data(step.after.utf8)) else { return .unavailable("The setting changed again.") }
            return .ready(["setting": .string(step.subject), "value": old])
        } catch { return .unavailable("I can't read that setting.") }
    }

    @concurrent private static func policyFields(_ keys: [String: JSONValue], root: URL) async throws -> [String: JSONValue] {
        try TrustCenter.fields(keys, in: TrustCenter(dataRoot: root).loadSavedPolicyChecked())
    }

    @concurrent private static func local(_ step: UndoStep, root: URL) async -> Self {
        do {
            switch step.action {
            case "layout.write": return try SurfaceLayoutStore.undoState(root, step)
            case "agent.recipe_write": return try AgentRecipeStore.undoState(root, step)
            case "files.trash", "make.remove": return try trash(step, root: root)
            default: return .unavailable("I can't take that step back.")
            }
        } catch { return .unavailable("I couldn't check that change. " + error.localizedDescription) }
    }

    func showing(_ original: TranscriptChange, button: Bool) -> TranscriptChange {
        var change = original
        switch self {
        case .ready:
            if button { change.takesBack = true }
        case .another(let name, _):
            change.said += " · That name is taken"
            if button {
                change.takesBack = true
                change.alternateName = name
            }
        case .back(let path):
            change.said = "Already back"
            if let path {
                if change.act == "make.remove" { change.link = "page:desk/made:" + (path as NSString).lastPathComponent }
                else if button { change.link = "file:" + path }
            }
        case .unavailable(let reason): change.said += " · " + reason
        }
        return change
    }

    static func places(_ step: UndoStep) -> [String] { [step.before, step.after, alternate(step).path] }

    private static func alternate(_ step: UndoStep) -> URL {
        let old = URL(fileURLWithPath: step.before)
        let name = step.action == "make.remove" ? MakeStudio.returnRef(step) : old.deletingPathExtension().lastPathComponent + " (restored)"
            + (old.pathExtension.isEmpty ? "" : "." + old.pathExtension)
        return old.deletingLastPathComponent().appendingPathComponent(name)
    }

    static func trash(_ step: UndoStep, root: URL) throws -> Self {
        guard let identity = step.identity, step.before.hasPrefix("/"), step.after.hasPrefix("/"),
              !step.before.contains("\0"), !step.after.contains("\0") else { return .unavailable("I can't identify the item.") }
        let old = URL(fileURLWithPath: step.before), trash = URL(fileURLWithPath: step.after)
        let piece = step.action == "make.remove"
        let studio = MakeStudio(dataRoot: root)
        let alternate = alternate(step)
        let original = try VerifiedPath.identity(at: old)
        let source = try VerifiedPath.identity(at: trash)
        if source != identity {
            let returned: URL
            if original == identity { returned = old }
            else if try VerifiedPath.identity(at: alternate) == identity { returned = alternate }
            else { return .unavailable("I no longer have that item in the Trash.") }
            if piece { _ = try studio.checkReturn(step, at: returned) }
            return .back(returned.path)
        }
        if piece { _ = try studio.checkReturn(step, at: trash) }
        guard try VerifiedPath.identity(at: old.deletingLastPathComponent()) != nil else {
            return .unavailable("I no longer have the original folder.")
        }
        func move(to target: URL) -> [String: JSONValue] {
            ["path": .string(step.after), "destination": .string(target.path)]
        }
        if original == nil { return .ready(move(to: old)) }
        guard try VerifiedPath.identity(at: alternate) == nil else { return .unavailable("Both names are taken.") }
        return .another(alternate.lastPathComponent, move(to: alternate))
    }
}
