import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MacInjectionArgRedaction.swift` | Detect and replace secret injection arguments; a Mac act's expectation (after, a step's until) is redacted like its typed text |

public enum MacInjectionArgRedaction {
    private static let actSecretKeys = ["text", "value", "after"]
    private static let actStepSecretKeys = actSecretKeys + ["until"]
    private static let structuredSecretKeys: Set<String> = ["fields", "after"]

    static let secretKeysByTool: [String: [String]] = [
        "keystroke": ["text"],
        "clipboard_write": ["text"],
        "ax_act": ["value"],
        "act": actSecretKeys,
        "browser.chrome_type": ["text", "value", "fields"],
        "browser.chrome_fill": ["text", "value", "fields"],
        "browser.chrome_keypress": ["key"],
        "browser.chrome_navigate": ["text", "value", "fields"],
        "interaction_act": ["value"],
        "chat_working_memory": ["text"],
    ]

    public static func carriesSecretArgs(tool: String, turn: Turn?, catalog: [String: AppActionBinding]? = nil) -> Bool {
        secretKeysByTool[normalized(tool)] != nil || argumentProtectionReason(tool, turn: turn, catalog: catalog) != nil
    }

    private static func argumentProtectionReason(_ tool: String, turn: Turn?, catalog: [String: AppActionBinding]?) -> String? {
        let name = tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if AuthoredToolEffects.isPrimitiveEffect(name) { return nil }
        if name == "app" || AppActionBinding.declaredSchema(name) != nil || AppActionBinding.declaredBinding(name) != nil
            || AppActionBinding.bindsTool(name) { return nil }
        do {
            if try AppActionBinding.binding(name, turn: turn, catalog: catalog) != nil { return nil }
            return unknownActionPrefix + "No action is called \(name); nothing ran. Find the one you mean with app {find:\"\(name)\"}."
        } catch {
            if let correction = argumentCorrection(for: error) { return correction }
            return """
                The call's argument contract could not be read: \(error.localizedDescription). Its arguments were withheld; repair the catalog before \
                submitting the original call again.
                """
        }
    }

    private static let argumentContractUnavailableKey = "_nativeagent_argument_contract_unavailable"
    private static let argumentCorrectionPrefix = ToolFailureError.Recovery.correctArguments.rawValue + ": "

    private static func argumentCorrection(for error: any Error) -> String? {
        guard let failure = error as? ToolFailureError, failure.recovery == .correctArguments else { return nil }
        return argumentCorrectionPrefix + (failure.instruction ?? failure.message)
    }

    static func argumentCorrectionReason(_ reason: String) -> String? {
        guard reason.hasPrefix(argumentCorrectionPrefix) else { return nil }
        return String(reason.dropFirst(argumentCorrectionPrefix.count))
    }

    private static let unknownActionPrefix = "unknown_action: "

    public static func unknownActionReason(in value: JSONValue) -> String? {
        guard let reason = withheldArgumentReason(in: value), reason.hasPrefix(unknownActionPrefix) else { return nil }
        return String(reason.dropFirst(unknownActionPrefix.count))
    }

    public static func withheldArgumentReason(in value: JSONValue, includingUnknownActions: Bool = true) -> String? {
        switch value {
        case .object(let object):
            if let reason = object[argumentContractUnavailableKey]?.stringValue,
               includingUnknownActions || !reason.hasPrefix(unknownActionPrefix) { return reason }
            for value in object.values {
                if let reason = withheldArgumentReason(in: value, includingUnknownActions: includingUnknownActions) { return reason }
            }
        case .array(let values):
            for value in values {
                if let reason = withheldArgumentReason(in: value, includingUnknownActions: includingUnknownActions) { return reason }
            }
        default: break
        }
        return nil
    }

    private static func withheld(_ reason: String) -> [String: JSONValue] {
        [argumentContractUnavailableKey: .string(reason)]
    }

    public static func appDoorSecretKeys(_ input: [String: JSONValue]) -> [String] {
        let keys = input["action"]?.stringValue.flatMap { AppActionBinding.declaredBinding($0)?.secretArgs } ?? []
        let foldedTool = ToolNameAliases.ranTool("app", input: input)
        return Array(Set(keys + (secretKeysByTool[normalized(foldedTool)] ?? []))).sorted()
    }

    private static func namesAppDoorSecretAction(_ source: String) -> Bool {
        let text = source.lowercased()
        let words = Set(text.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init))
        guard let declared = try? AppActionBinding.secretActionIDs else { return true }
        let actions = declared
            + secretKeysByTool.keys.compactMap { ToolNameAliases.appAction($0) }
        return actions.contains { id in
            text.contains(id) || id.split(separator: ".").allSatisfy { words.contains(String($0)) }
        }
    }

    private static let withheldScript = "[redacted: this script names an action that takes"
    private static let appDoorScriptPlaceholder = withheldScript + " typed words or a key, and its code could not be read]"

    public static func shownScript(_ source: String) -> String {
        guard !source.hasPrefix(withheldScript), namesAppDoorSecretAction(source) else { return source }
        guard let names = try? AppActionBinding.argumentNames else { return appDoorScriptPlaceholder }
        let secret = names.secret.union(secretKeysByTool.values.joined()).union(actStepSecretKeys)
        return ScriptTextRedaction(
            secretNames: secret,
            argumentNames: names.all.union(["action", "actions", "args", "because", "expected_version", "preview", "step"]),
            takes: { action, name in
                guard let binding = AppActionBinding.declaredBinding(action), let bound = try? binding.boundArguments([name: .string("x")]) else { return false }
                return !bound.isEmpty && bound.keys.allSatisfy { binding.declaredArguments.contains($0) && !secret.contains($0) }
            },
            isAction: { AppActionBinding.declaredBinding($0) != nil }).shown(source) ?? appDoorScriptPlaceholder
    }

    public static func hiddenScriptText(tool: String, input: [String: JSONValue]) -> ToolFailureError? {
        guard normalized(tool) == "app", case .string(let script)? = input["script"] else { return nil }
        let whole = script.hasPrefix(withheldScript)
        guard whole || ScriptTextRedaction.marks(script) else { return nil }
        return ToolFailureError(
            whole ? "This script was saved without its code, so there is nothing to run."
                : "This script still has hidden text where its typed words were: a saved script keeps its code and hides what may be typed. Nothing ran.",
            effects: .none, code: "script_text_hidden", status: .refused,
            instruction: whole ? "Write the script again and run it." : "Put the real words back in place of each [hidden text, …] and run it again.",
            recovery: .correctArguments)
    }

    public static func redacted(tool: String, input: [String: JSONValue], turn: Turn?, catalog: [String: AppActionBinding]? = nil) -> [String: JSONValue] {
        if withheldArgumentReason(in: .object(input)) != nil {
            return withheld("This call contains withheld arguments. Submit the original call after its current argument contract is available.")
        }
        let action = JSONValue.string(tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        if tool.contains("."), AppActionBinding.declaredBinding(tool) != nil,
           case .object(let args)? = redacted(tool: "app", input: ["action": action, "args": .object(input)], turn: turn, catalog: catalog)["args"] {
            return args
        }
        if normalized(tool) == "app" {
            let input = ToolNameAliases.doorCall("app", input)
            var out = input
            if case .string(let script)? = input["script"] { out["script"] = .string(shownScript(script)) }
            switch input["actions"] {
            case .array(let entries)?:
                out["actions"] = .array(entries.map { if case .object(let call) = $0 { .object(redacted(tool: "app", input: call, turn: turn,
                    catalog: catalog)) } else { $0 } })
            case .object(let call)?: out["actions"] = .object(redacted(tool: "app", input: call, turn: turn, catalog: catalog))
            default: break
            }
            if let action = input["action"]?.stringValue, let reason = argumentProtectionReason(action, turn: turn, catalog: catalog), input["args"] != nil {
                out["args"] = .object(withheld(reason))
                return out
            }
            if let action = input["action"]?.stringValue, case .object(let args)? = input["args"] {
                do {
                    guard let binding = try AppActionBinding.binding(action, turn: turn, catalog: catalog) else {
                        out["args"] = .object(withheld("The action has no argument contract. Submit the original call after repairing its catalog."))
                        return out
                    }
                    out["args"] = .object(try binding.boundArguments(args))
                } catch {
                    out["args"] = .object(withheld(argumentCorrection(for: error)
                        ?? "The action's arguments could not be bound: \(error.localizedDescription)"))
                    return out
                }
            }
            let keys = appDoorSecretKeys(out)
            if !keys.isEmpty, case .object(let args)? = out["args"] {
                let safeArgs = redacting(keys, in: args)
                let foldedTool = ToolNameAliases.ranTool("app", input: input)
                out["args"] = .object(foldedTool == "app" ? safeArgs : redacted(tool: foldedTool, input: safeArgs, turn: turn, catalog: catalog))
            }
            if input["actions"] ?? .null != .null, input["action"]?.stringValue == nil, out["args"] ?? .null != .null {
                out.removeValue(forKey: "args")
            }
            return out
        }
        guard let keys = secretKeysByTool[normalized(tool)] else {
            return argumentProtectionReason(tool, turn: turn, catalog: catalog).map(withheld) ?? input
        }
        let canonical: [String: JSONValue]
        if let id = ToolNameAliases.appAction(tool, input: input), let binding = AppActionBinding.declaredBinding(id) {
            do {
                canonical = binding.arguments(try binding.boundArguments(ToolNameAliases.doorArgs(tool, input)))
            } catch { return withheld("The action's arguments could not be bound: \(error.localizedDescription)") }
        } else { canonical = input }
        var out = redacting(keys, in: canonical)
        if normalized(tool) == "act", case .array(let steps)? = canonical["steps"] {
            out["steps"] = .array(steps.map { step in
                guard case .object(let args) = step else { return step }
                return .object(redacting(actStepSecretKeys, in: args))
            })
        }
        return out
    }

    private static func secret(_ key: String, in input: [String: JSONValue]) -> String? {
        if structuredSecretKeys.contains(key), let fields = input[key], fields != .null {
            return try? fields.serialize(pretty: false)
        }
        guard case .string(let value)? = input[key] else { return nil }
        return value
    }

    private static func redacting(_ keys: [String], in input: [String: JSONValue]) -> [String: JSONValue] {
        var out = input
        for key in keys {
            let secret = secret(key, in: input)
            guard secret != nil || (structuredSecretKeys.contains(key) && input[key] != nil && input[key] != .null) else { continue }
            out.removeValue(forKey: key)
            if let secret {
                out["\(key)_character_count"] = .int(Int64(secret.count))
                out["\(key)_sha256"] = .string(SHA256Hex.of(utf8: secret))
            }
            out["\(key)_redacted"] = .bool(true)
        }
        return out
    }

    public static func extractSecrets(tool: String, input: [String: JSONValue], turn: Turn?) throws -> [String: String] {
        if normalized(tool) == "app" {
            let input = ToolNameAliases.doorCall("app", input)
            guard case .object(let args)? = input["args"] else { return [:] }
            guard let binding = try AppActionBinding.action(input: input, turn: turn) else {
                throw ToolFailureError("This call has no argument contract for protected replay. Nothing ran.", effects: .none,
                    code: "tool_schema_unavailable")
            }
            return extractSecrets(
                tool: ToolNameAliases.ranTool("app", input: input),
                input: try binding.boundArguments(args),
                keys: appDoorSecretKeys(input)
            )
        }
        return extractSecrets(tool: tool, input: input, keys: secretKeysByTool[normalized(tool)] ?? [])
    }

    private static func extractSecrets(tool: String, input: [String: JSONValue], keys: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for key in keys {
            if let secret = secret(key, in: input) { out[key] = secret }
        }
        if normalized(tool) == "act", case .array(let steps)? = input["steps"] {
            for (index, step) in steps.enumerated() {
                guard case .object(let args) = step else { continue }
                for key in actStepSecretKeys {
                    out["steps.\(index).\(key)"] = secret(key, in: args)
                }
            }
        }
        return out
    }

    public static func rehydrated(
        tool: String,
        input: [String: JSONValue],
        secrets: [String: String]
    ) -> [String: JSONValue] {
        if normalized(tool) == "app" {
            guard case .object(let args)? = input["args"] else { return input }
            var out = input
            out["args"] = .object(rehydrated(
                tool: ToolNameAliases.ranTool("app", input: input),
                input: args,
                secrets: secrets,
                keys: appDoorSecretKeys(input)
            ))
            return out
        }
        return rehydrated(tool: tool, input: input, secrets: secrets, keys: secretKeysByTool[normalized(tool)] ?? [])
    }

    private static func rehydrated(
        tool: String,
        input: [String: JSONValue],
        secrets: [String: String],
        keys: [String]
    ) -> [String: JSONValue] {
        var out = input
        for key in keys {
            guard let secret = secrets[key] else { continue }
            if structuredSecretKeys.contains(key) {
                guard let fields = try? JSONValue.parse(Data(secret.utf8)) else { continue }
                out[key] = fields
            } else {
                out[key] = .string(secret)
            }
            out.removeValue(forKey: "\(key)_character_count")
            out.removeValue(forKey: "\(key)_sha256")
            out.removeValue(forKey: "\(key)_redacted")
        }
        if normalized(tool) == "act", case .array(let steps)? = input["steps"] {
            out["steps"] = .array(steps.enumerated().map { index, step in
                guard case .object(let args) = step else { return step }
                var stepSecrets: [String: String] = [:]
                for key in actStepSecretKeys {
                    stepSecrets[key] = secrets["steps.\(index).\(key)"]
                }
                return .object(rehydrated(tool: "keystroke", input: args, secrets: stepSecrets, keys: actStepSecretKeys))
            })
        }
        return out
    }

    public static func redactedPayload(tool: String, payload: JSONValue, turn: Turn?, catalog: [String: AppActionBinding]? = nil) -> JSONValue {
        guard case .object(let obj) = payload else { return payload }
        return .object(redacted(tool: tool, input: obj, turn: turn, catalog: catalog))
    }

    public static func isRedacted(tool: String, input: [String: JSONValue]) -> Bool {
        if normalized(tool) == "app" {
            if hiddenScriptText(tool: tool, input: input) != nil { return true }
            guard case .object(let args)? = input["args"] else { return false }
            return isRedacted(
                tool: ToolNameAliases.ranTool("app", input: input),
                input: args,
                keys: appDoorSecretKeys(input)
            )
        }
        return isRedacted(tool: tool, input: input, keys: secretKeysByTool[normalized(tool)] ?? [])
    }

    private static func isRedacted(tool: String, input: [String: JSONValue], keys: [String]) -> Bool {
        for key in keys {
            if case .bool(true)? = input["\(key)_redacted"] { return true }
        }
        if normalized(tool) == "act", case .array(let steps)? = input["steps"] {
            return steps.contains { step in
                guard case .object(let args) = step else { return false }
                return isRedacted(tool: "keystroke", input: args, keys: actStepSecretKeys)
            }
        }
        return false
    }

    public static func sha256(_ value: String) -> String? {
        SHA256Hex.of(utf8: value)
    }

    public static func normalized(_ tool: String) -> String {
        ToolNameAliases.canonical(tool).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
