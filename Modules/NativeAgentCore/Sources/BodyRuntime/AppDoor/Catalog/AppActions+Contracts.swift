import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
import ProviderRouting
import MindCore
import NativeAgentShared
// Blueprint: | `AppActions+Contracts.swift` | Argument shapes, dependency flags and canonical live contracts |

extension AppActions {
    public static func authored(dataRoot: URL = PersistenceCore.defaultDataRoot(), turn: Turn?) throws -> [AppAction] {
        try ActionCatalogue.read(dataRoot: dataRoot, turn: turn).authored
    }

    static func authored(catalog: [AppAction], snapshot: ToolDispatcher.AuthoredCatalog) throws -> [AppAction] {
        let known = Set(catalog.map(\.id))
        let tools = snapshot.tools.filter { tool in
            (!tool.answering || tool.answer != nil) && (tool.action.map { !known.contains($0) } ?? true)
        }
        let toolsByID = Dictionary(tools.map { ($0.action ?? ToolNameAliases.authoredAction($0.schema.name), $0) },
                                   uniquingKeysWith: { first, _ in first })
        let actionByTool = Dictionary(toolsByID.map { ($0.value.schema.name, $0.key) }, uniquingKeysWith: { first, _ in first })
        var classified = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let dependenciesByID = toolsByID.mapValues { tool in
            tool.actions.map { dependency in
                let key = dependency.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if classified[key] != nil || toolsByID[key] != nil { return key }
                return ToolNameAliases.authoredTool(key).flatMap { actionByTool[$0] } ?? key
            }
        }
        var indices: [String: Int] = [:]
        var lowLinks: [String: Int] = [:]
        var stack: [String] = []
        var visiting: Set<String> = []
        func classify(_ id: String) throws {
            guard classified[id] == nil, indices[id] == nil, toolsByID[id] != nil,
                  let outgoing = dependenciesByID[id] else { return }
            let index = indices.count
            indices[id] = index
            var lowLink = index
            stack.append(id)
            visiting.insert(id)
            for dependency in outgoing {
                if indices[dependency] == nil {
                    try classify(dependency)
                    if let dependencyLink = lowLinks[dependency] { lowLink = min(lowLink, dependencyLink) }
                } else if visiting.contains(dependency), let dependencyIndex = indices[dependency] {
                    lowLink = min(lowLink, dependencyIndex)
                }
            }
            lowLinks[id] = lowLink
            guard lowLink == index else { return }
            var members: [String] = []
            while let member = stack.popLast() {
                visiting.remove(member)
                members.append(member)
                if member == id { break }
            }
            let memberIDs = Set(members)
            let nodes = members.compactMap { member in
                toolsByID[member].flatMap { tool in dependenciesByID[member].map { (id: member, tool: tool, dependencies: $0) } }
            }
            let cyclic = members.count > 1 || outgoing.contains(id)
            let dependencies = nodes.flatMap { $0.dependencies }
                .filter { !memberIDs.contains($0) }.map { classified[$0] }
            let dependenciesRead = dependencies.allSatisfy { $0?.read == true }
            let dependenciesIrreversible = dependencies.contains { $0?.irreversible == true }
            let dependenciesScreen = dependencies.contains { $0?.screen == true }
            let authoredIrreversible = nodes.contains {
                !Set($0.tool.permissions).isDisjoint(with: ["shell", "arbitrary_file_write"])
            }
            let reach = (dependencies.map { $0?.reaches ?? .write }
                + nodes.flatMap { $0.tool.permissions }.map(PermissionLaw.permissionClass)).max() ?? .read
            let reachesPerson = dependencies.contains { dependency in
                guard let dependency else { return true }
                if dependency.read { return false }
                if dependency.authored { return dependency.reach == .person }
                guard dependency.isFold else { return false }
                return ![.core, .alwaysOn, .browser].contains(dependency.binding.descriptor?.bucket ?? .unclassified)
            } || PermissionLaw.reach(ofPermissions: nodes.flatMap { $0.tool.permissions }) == .person
            for node in nodes {
                let member = node.id, tool = node.tool
                let parameters = try JSONValue.parse(tool.schema.parametersJSON)
                let declaredRead = parameters.objectValue?["readOnly"] == .bool(true)
                let answered = tool.answer
                let read = answered.map { _ in tool.schema.toolClass == .read } ?? (!cyclic && reach == .read && dependenciesRead
                    && (node.dependencies.isEmpty ? declaredRead : true))
                let toolClass: ToolClass = read ? .read : max(.write, reach, tool.schema.toolClass ?? .write)
                let capabilities = read ? toolClass.baseCapabilities : tool.schema.capabilities.subtracting(.safeRead).union(toolClass.baseCapabilities)
                let schema = LLMToolSchema(name: tool.schema.name, toolClass: toolClass, reach: reachesPerson ? .person : .agent,
                    capabilities: capabilities, macIntegration: tool.schema.macIntegration, description: tool.schema.description,
                    parametersJSON: tool.schema.parametersJSON)
                let named = { (names: [String]) in names.isEmpty ? "none" : names.joined(separator: ", ") }
                let warn = answered.map { $0["warn"]?.stringValue ?? "" } ?? """
                    Resolved class: \(toolClass); reach: \(reachesPerson ? "person" : "agent") (includes action dependencies). \
                    Declared primitives: \(named(tool.permissions)); actions: \(named(tool.actions))
                    """
                let kinds = try Self.kinds
                let returns = answered?["returns"].flatMap { AnswerForm.parsed($0, kinds: { kinds[$0] }) } ?? .open
                classified[member] = AppAction(member, tool.page ?? "diagnostics",
                             answered?["summary"]?.stringValue ?? firstSentence(tool.schema.description),
                             try ToolSignature.doorArgs(schema: parameters.foundationObject).map(DoorActionArguments.Field.init(admitted:)), answers: OpenAnswer.self,
                             ways: DoorActionArguments.Way.declared(in: parameters),
                             examples: parameters.objectValue?["examples"]?.arrayValue?.compactMap(\.objectValue) ?? [],
                             irreversible: cyclic || dependenciesIrreversible || authoredIrreversible || answered?["irreversible"] == .bool(true),
                             toolClass: toolClass, reach: reachesPerson ? .person : .agent,
                             capabilities: capabilities, screen: dependenciesScreen || answered?["screen"] == .bool(true),
                             warn: warn,
                             tool: tool.schema.name, input: answered == nil ? [:] : ["verb": .string(member)], read: read, versionExempt: true,
                             returns: returns,
                             schema: schema, partAction: tool.action != nil, folded: false, bundled: tool.bundled, hasDeclaredPage: tool.page != nil)
            }
        }
        let selected = Array(toolsByID.keys)
        for id in selected { try classify(id) }
        return selected.sorted().compactMap { classified[$0] }
    }

    static func dependencyContract(_ action: AppAction) throws -> JSONValue {
        let args = try action.arguments.projection(action).schema
        return .object(["id": .string(action.id), "args_schema": AbilityStore.contractSchema(args),
            "returns": .string(action.answerForm.spelled()), "revision": .int(Int64(action.revision)),
            "read": .bool(action.read), "readWhen": .object(action.readWhen),
            "irreversible": .bool(action.irreversible), "owner": .bool(action.isPersonOwned)])
    }

}
