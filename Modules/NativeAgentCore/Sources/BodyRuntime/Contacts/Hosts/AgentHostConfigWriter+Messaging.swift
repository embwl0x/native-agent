import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentHostConfigWriter+Messaging.swift` | Messaging-permission grants and removal through checked host config splices. |

extension AgentHostConfigWriter {
    static func messagingRules(server: String, syntax: AgentHostRow.MessagingPermissionSyntax) throws -> [String] {
        guard !server.isEmpty, server.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw Failure.unparsable("invalid messaging server name")
        }
        return ["agent_message", "agent_reply"].map { syntax.rule(server: server, tool: $0) }
    }

    static func grantMessaging(configuration: AgentHostConfigWriter.Operation, path: String, server: String, syntax: AgentHostRow.MessagingPermissionSyntax,
        peerID: String,
                                          recordURL: URL) throws -> Outcome {
        let rules = try messagingRules(server: server, syntax: syntax)
        let allowanceOwner = path + " " + (syntax == .toolDefaults ? toolPermissionPath.joined(separator: ".") : "permissions.allow")
        if let owner = try backupRecords(at: recordURL).last?.jsonOwnership {
            guard owner.command == "antigravity-messaging", owner.peerID == peerID, owner.name == server else {
                throw Failure.unparsable("messaging permission ownership belongs to another connection")
            }
            let (current, _) = try read(path: path)
            try checkMessagingConflicts(current, server: server, syntax: syntax, rules: rules, path: path)
            let allowed = try messagingAllow(current, rules: rules, syntax: syntax).rules
            guard rules.allSatisfy(allowed.contains) else {
                throw Failure.unparsable(
                    "this connection's messaging allowances were changed or removed; review \(allowanceOwner). They were not restored automatically")
            }
            return Outcome(path: path, backupPath: nil, removed: false)
        }
        return try edit(configuration: configuration, path: path, backupRecordURL: recordURL, initial: Data("{}".utf8), ownership: { data in
            let original = try messagingAllow(data, rules: rules, syntax: syntax)
            return JSONOwnership(command: "antigravity-messaging", peerID: peerID, name: server,
                original: original.value, originalMember: original.member)
        }) { data, configuration in
            try checkMessagingConflicts(data, server: server, syntax: syntax, rules: rules, path: path)
            let existing = try messagingAllow(data, rules: rules, syntax: syntax).rules
            let added = rules.filter { !existing.contains($0) }
            guard !added.isEmpty else { return nil }
            if configuration.mode == .verifyExisting {
                throw ToolFailureError("This contact's messaging allowances in \(path) need reconciliation. Connect it again to add its two messaging tools.",
                    effects: .none, owner: allowanceOwner, nextCall: ToolFailureError.call("app", [
                        "action": .string("agent.connect"), "args": .object(["name": .string("peer:" + peerID)])]))
            }
            return try spliceMessagingAllow(data, rules: rules, allowed: existing + added, syntax: syntax)
        }
    }

    static func removeMessaging(configuration: AgentHostConfigWriter.Operation, path: String, server: String, syntax: AgentHostRow.MessagingPermissionSyntax,
        peerID: String,
                                           recordURL: URL) throws {
        guard let owner = try backupRecords(at: recordURL).last?.jsonOwnership else { return }
        guard owner.command == "antigravity-messaging", owner.peerID == peerID, owner.name == server else {
            throw Failure.unparsable("messaging permission ownership does not match this connection")
        }
        let baseline = try permissionArray(owner.original)
        let rules = try messagingRules(server: server, syntax: syntax)
        let added = rules.filter { !baseline.contains($0) }
        _ = try edit(configuration: configuration, path: path, backupRecordURL: recordURL, removing: true) { data, _ in
            let current = try messagingAllow(data, rules: rules, syntax: syntax).rules
            let retained = current.filter { !added.contains($0) }
            guard current != retained else { return nil }
            return try spliceMessagingAllow(data, rules: rules, allowed: retained, syntax: syntax,
                removeEmpty: owner.original == nil, originalMember: retained == baseline ? owner.originalMember : nil)
        }
        try removeBackups(path: path, recordURL: recordURL)
    }

    static func grantClaudeSessionInbound(configuration: Operation, path: String, peerID: String, recordURL: URL) throws -> Outcome {
        if let owned = try claudeSessionInboundOwner(recipePath: path, peerID: peerID, recordURL: recordURL), owned.path != path {
            throw Failure.unparsable("Claude Code cross-session messaging is still owned in \(owned.path). Restore the recipe path or disconnect first")
        }
        return try edit(configuration: configuration, path: path, backupRecordURL: recordURL, initial: Data("{}".utf8),
                        recordBeforePublishing: true, ownership: { data in
            return JSONOwnership(command: claudeSessionInboundOwnerKind, peerID: peerID, name: claudeSessionInboundKey,
                original: try JSONEntrySplice.member(data, path: [claudeSessionInboundKey]), settingsPath: path)
        }) { data, configuration in
            guard try !acceptsClaudeSessionInbound(data) else { return nil }
            if configuration.mode == .verifyExisting {
                throw ToolFailureError("Claude Code's crossSessionInbound in \(path) is missing or does not accept messages. Reconnect Claude Code and approve the setting.",
                    effects: .none, owner: path, nextCall: ToolFailureError.call("app", [
                        "action": .string("agent.connect"), "args": .object(["name": .string("peer:" + peerID)])]))
            }
            let value = JSONEntrySplice.quoted(claudeSessionInboundValue)
            return (try JSONEntrySplice.setMember(data, path: [claudeSessionInboundKey], value: value), false, false)
        }
    }

    static func removeClaudeSessionInbound(configuration: Operation, recipePath: String?, peerID: String, recordURL: URL) throws {
        guard let (path, owner) = try claudeSessionInboundOwner(recipePath: recipePath, peerID: peerID, recordURL: recordURL) else { return }
        _ = try edit(configuration: configuration, path: path, backupRecordURL: recordURL, removing: true, cleanupBackups: false) { data, _ in
            guard try acceptsClaudeSessionInbound(data) else { return nil }
            let restored = try JSONEntrySplice.setMember(data, path: [claudeSessionInboundKey], value: owner.original)
            return (restored, false, owner.original == nil)
        }
        if configuration.mode == .write { try removeBackups(path: path, recordURL: recordURL) }
    }

    private static let claudeSessionInboundKey = "crossSessionInbound"
    private static let claudeSessionInboundValue = "accept"
    private static let claudeSessionInboundOwnerKind = "claude-cross-session-inbound"

    private static func acceptsClaudeSessionInbound(_ data: Data) throws -> Bool {
        guard let value = try JSONEntrySplice.member(data, path: [claudeSessionInboundKey]) else { return false }
        return (try? JSONDecoder().decode(String.self, from: Data(value.utf8))) == claudeSessionInboundValue
    }

    private static func claudeSessionInboundOwner(recipePath: String?, peerID: String, recordURL: URL) throws
        -> (path: String, owner: JSONOwnership)? {
        guard let record = try backupRecords(at: recordURL).last else { return nil }
        guard let owner = record.jsonOwnership, owner.command == claudeSessionInboundOwnerKind, owner.peerID == peerID,
              owner.name == claudeSessionInboundKey, let path = owner.settingsPath ?? recipePath, record.path.hasPrefix(path + ".") else {
            throw Failure.unparsable("Claude Code cross-session messaging ownership does not match this connection or settings file")
        }
        return (path, owner)
    }

    private static let toolPermissionPath = ["agent", "tool_permissions", "tools"]
    private static let toolAllowance = "{\"default\":\"allow\"}"

    private static func messagingAllow(_ data: Data, rules: [String], syntax: AgentHostRow.MessagingPermissionSyntax) throws
        -> (value: String?, member: String?, rules: [String]) {
        if syntax == .toolDefaults {
            var allowed: [String] = []
            for rule in rules {
                if let value = try JSONEntrySplice.member(data, path: toolPermissionPath + [rule]),
                   try isToolAllowance(value) { allowed.append(rule) }
            }
            let value = String(decoding: try JSONSerialization.data(withJSONObject: allowed), as: UTF8.self)
            return (value, nil, allowed)
        }
        let entry = try JSONEntrySplice.entry(data, name: "allow", containerKey: "permissions", comments: true, trailingCommas: true)
        return (entry?.value, entry?.member, try permissionArray(entry?.value))
    }

    private static func spliceMessagingAllow(_ data: Data, rules: [String], allowed: [String],
        syntax: AgentHostRow.MessagingPermissionSyntax, removeEmpty: Bool = false, originalMember: String? = nil) throws
        -> (data: Data, replaced: Bool, removed: Bool)? {
        if syntax == .toolDefaults {
            var output = data
            for rule in rules {
                let path = toolPermissionPath + [rule]
                let current = try JSONEntrySplice.member(output, path: path)
                if allowed.contains(rule) {
                    if current == nil { output = try JSONEntrySplice.setMember(output, path: path, value: toolAllowance) }
                } else if let current, try isToolAllowance(current) {
                    output = try JSONEntrySplice.setMember(output, path: path, value: nil)
                }
            }
            return output == data ? nil : (output, false, allowed.isEmpty)
        }
        if allowed.isEmpty && removeEmpty {
            return try JSONEntrySplice.remove(data, name: "allow", containerKey: "permissions", comments: true, trailingCommas: true)
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: allowed, options: [.withoutEscapingSlashes]), as: UTF8.self)
        return try JSONEntrySplice.upsert(data, name: "allow", entryJSON: json,
            containerKey: "permissions", comments: true, trailingCommas: true, originalMember: originalMember, fragment: true)
    }

    private static func isToolAllowance(_ value: String) throws -> Bool {
        let bytes = try JSONEntrySplice.validatedBytes(Data(value.utf8), comments: true, trailingCommas: true)
        _ = try JSONEntrySplice.member(Data(value.utf8), path: ["default"])
        let object = try JSONSerialization.jsonObject(with: Data(bytes)) as? NSDictionary
        return object == ["default": "allow"] as NSDictionary
    }

    private static func permissionEntry(_ data: Data, _ key: String) throws -> String? {
        try JSONEntrySplice.entry(data, name: key, containerKey: "permissions", comments: true, trailingCommas: true)?.value
    }

    private static func checkMessagingConflicts(_ data: Data, server: String,
        syntax: AgentHostRow.MessagingPermissionSyntax, rules: [String], path: String) throws {
        if syntax == .toolDefaults {
            for rule in rules {
                if let value = try JSONEntrySplice.member(data, path: toolPermissionPath + [rule]),
                   try !isToolAllowance(value) {
                    throw ToolFailureError("""
                        An existing tool permission for \(rule) in \(path) constrains this connection's messaging. It was left intact and nothing \
                        was connected.
                        """,
                        effects: .none, owner: path + " agent.tool_permissions.tools." + rule,
                        tap: "Zed settings › agent › tool_permissions › tools (\(path))", personDecides: true)
                }
            }
            return
        }
        for key in ["deny", "ask"] {
            let blocked = try permissionRules(data, key).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !blocked.contains(where: { rule in
                switch syntax {
                case .mcpCall:
                    return ["*", "mcp", "mcp(\(server))", "mcp(*)", "mcp(\(server)/*)"].contains(rule) || rules.contains(rule)
                case .doubleUnderscore:
                    let tool = String(rule.prefix { $0 != "(" })
                    let pattern = "^" + NSRegularExpression.escapedPattern(for: tool)
                        .replacingOccurrences(of: "\\*", with: ".*") + "$"
                    return rules.contains { name in
                        name.range(of: pattern, options: .regularExpression) != nil
                            || (tool.hasPrefix("mcp__") && name.hasPrefix(tool + "__"))
                    }
                case .toolDefaults: return false
                }
            }) else {
                throw ToolFailureError("""
                    An existing \(key) rule in \(path) covers or ambiguously constrains this connection's messaging tools. That rule is the \
                    user's decision; it was left intact and nothing was connected.
                    """,
                    effects: .none, owner: path + " permissions." + key,
                    tap: "Settings › permissions › \(key) (\(path))", personDecides: true)
            }
        }
    }

    private static func permissionRules(_ data: Data, _ key: String) throws -> [String] {
        try permissionArray(permissionEntry(data, key))
    }

    private static func permissionArray(_ value: String?) throws -> [String] {
        guard let value else { return [] }
        let bytes = try JSONEntrySplice.validatedBytes(Data(("{\"value\":" + value + "}").utf8), comments: true, trailingCommas: true)
        guard let object = try JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
              let array = object["value"] as? [String] else {
            throw Failure.unparsable("permission rules must be an array of strings")
        }
        return array
    }
}
