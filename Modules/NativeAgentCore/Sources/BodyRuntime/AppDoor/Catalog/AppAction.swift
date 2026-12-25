import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
import ProviderRouting
import MindCore
import NativeAgentShared
// Blueprint: | `AppAction.swift` | Action declarations, folded gates, argument policy and effect receipts |

public struct AppAction: Sendable {
    public struct ArgumentReference: Sendable {
        public let parameter: String
        public let prefix: String
        public let qualifiers: [String]
    }
    public enum Owner: Sendable {
        case agent
        case person(String, instead: String? = nil, asks: Bool = true, freely: [String: JSONValue] = [:], name: String)
    }

    public let id: String
    public let page: String
    public let label: String
    public let scope: String
    let returnedScope: String
    public let schema: LLMToolSchema?
    public let partAction: Bool
    let hasDeclaredPage: Bool
    let part: String?
    public let folded: Bool
    public let bundled: Bool
    let arguments: DoorActionArguments
    let answerKeys: [String]
    let answers: any DoorAnswer.Type
    let returns: AnswerForm?
    let wholeWhen: [String: [String: JSONValue]]
    let looked: Set<String>
    public var args: [String] { arguments.spellings }
    public var subject: [String] { arguments.subject }
    public let owner: Owner
    public let lifecycle: CapabilityLifecycle.Action?
    public let irreversible: Bool
    public let toolClass: ToolClass
    public let screen: Bool
    typealias Topic = (name: String, words: String)
    let topics: [Topic]
    public let warn: String
    let brief: String
    let opening: String
    public let tool: String
    public let input: [String: JSONValue]
    public let rename: [String: String]
    public var argumentNames: [String: [String]] { arguments.names }
    public let argumentValues: [String: [String: JSONValue]]
    public var argumentReferences: [String: ArgumentReference] { arguments.references }
    public let read: Bool
    public let readWhen: [String: JSONValue]
    public let advisory: Bool
    public let versionExempt: Bool
    public let revision: Int
    public let reach: ToolReach
    public let capabilities: CapabilitySet
    let proves: String?
    public let voice: Bool
    public let grants: Bool
    private(set) var whose: WhoseWords?

    init(_ id: String, _ page: String, _ label: String, _ fields: [DoorActionArguments.Field] = [], answers: any DoorAnswer.Type,
         ways: [DoorActionArguments.Way] = [], examples: [[String: JSONValue]] = [],
         subject: [String] = [], owner: Owner = .agent,
         irreversible: Bool = false, toolClass: ToolClass? = nil, reach: ToolReach = .agent, capabilities: CapabilitySet? = nil,
         screen: Bool = false, warn: String = "", topics: [Topic] = [], brief: String = "", opening: String = "", tool: String = "",
         input: [String: JSONValue] = [:], rename: [String: String] = [:], read: Bool = false,
         argumentNames: [String: [String]] = [:], argumentValues: [String: [String: JSONValue]] = [:],
         argumentReferences: [String: ArgumentReference] = [:],
         versionExempt: Bool = false, revision: Int = 1, readWhen: [String: JSONValue] = [:], scope: String = "",
         advisory: Bool = false, returns: AnswerForm? = nil,
         lifecycle: CapabilityLifecycle.Action? = nil, schema: LLMToolSchema? = nil, partAction: Bool = false, grants: Bool = false,
         part: String? = nil, folded: Bool = false, bundled: Bool = false, voice: Bool = false, hasDeclaredPage: Bool = true,
         declaredSecrets: [String] = [], proves: String? = nil, answer: [String] = [], whole: [String: [String: JSONValue]] = [:],
         looked: Set<String> = []) {
        let toolClass = toolClass ?? (read ? .read : .write)
        let schema = schema ?? (folded ? AppActions.foldSchemas[tool] : nil)
        let hostNames = folded ? Dictionary(uniqueKeysWithValues: (ToolNameAliases.doorArgNames[tool] ?? [:]).map { ($0.value, $0.key) }) : [:]
        self.id = id; self.page = AppDoorNames.resolve(page); self.label = label; self.owner = owner
        self.topics = topics
        self.opening = opening
        self.irreversible = irreversible; self.toolClass = toolClass; self.screen = screen; self.warn = warn; self.brief = brief; self.tool = tool
        self.input = input; self.rename = hostNames.merging(rename) { _, declared in declared }; self.read = read
        self.arguments = DoorActionArguments(fields, subject: subject, names: argumentNames, references: argumentReferences,
                                             declaredSecrets: declaredSecrets, ways: ways, examples: examples)
        self.answerKeys = answer
        self.answers = answers
        self.returns = returns
        self.wholeWhen = whole
        self.looked = looked
        self.argumentValues = argumentValues
        self.versionExempt = versionExempt
        self.revision = revision
        self.readWhen = readWhen
        self.returnedScope = [scope, schema.map { ToolNameAliases.foldedProse(AppActions.argumentProse($0.description, tool: tool)) } ?? ""]
            .filter { !$0.isEmpty && $0 != label && $0 != label + "." }.joined(separator: " ")
        self.scope = [scope, fields.map(\.spelling).joined(separator: " "), schema?.description ?? "", schema.map { String(decoding: $0.parametersJSON, as: UTF8.self) } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " ")
        self.schema = schema
        self.partAction = partAction
        self.hasDeclaredPage = hasDeclaredPage
        self.part = part
        self.folded = folded
        self.bundled = bundled
        self.advisory = advisory
        self.proves = proves
        self.lifecycle = lifecycle
        self.reach = reach
        self.voice = voice
        self.grants = grants
        self.capabilities = capabilities ?? (toolClass == .read ? toolClass.baseCapabilities : toolClass.baseCapabilities.union(.appDataWrite))
    }

    static func fold(_ tool: String, _ page: String, id: String? = nil, _ label: String? = nil, _ args: [DoorActionArguments.Field]? = nil,
                     ways: [DoorActionArguments.Way] = [], examples: [[String: JSONValue]] = [], subject: [String] = [], input: [String: JSONValue] = [:], read: Bool = false,
                     argumentNames: [String: [String]] = [:], argumentValues: [String: [String: JSONValue]] = [:],
                     argumentReferences: [String: ArgumentReference] = [:],
                     irreversible: Bool = false, reach: ToolReach = .agent, capabilities: CapabilitySet = [.safeRead, .toolCall],
                         screen: Bool = false,
                     warn: String = "", brief: String = "", opening: String = "", versionExempt: Bool = false,
                     readWhen: [String: JSONValue] = [:], advisory: Bool = false,
                     lifecycle: CapabilityLifecycle.Action? = nil,
                     proves: String? = nil, answer: [String] = [], whole: [String: [String: JSONValue]] = [:],
                     looked: Set<String> = []) throws -> AppAction {
        guard let answers = ActionCatalog.catalog.tools[tool]?.answers else {
            throw ToolFailureError("\(tool) declares no answer.", effects: .none, code: "action_answer_undeclared")
        }
        return try hosted(tool, page, id: id, label, args, answers: answers, ways: ways, examples: examples, subject: subject, input: input, read: read, argumentNames: argumentNames,
            argumentValues: argumentValues, argumentReferences: argumentReferences, irreversible: irreversible, reach: reach, capabilities: capabilities,
            screen: screen, warn: warn, brief: brief, opening: opening, versionExempt: versionExempt, readWhen: readWhen, advisory: advisory, lifecycle: lifecycle, proves: proves,
            answer: answer, whole: whole, looked: looked)
    }

    static func hosted(_ tool: String, _ page: String, id: String? = nil, _ label: String? = nil, _ args: [DoorActionArguments.Field]? = nil,
                       answers: any DoorAnswer.Type, ways: [DoorActionArguments.Way] = [], examples: [[String: JSONValue]] = [],
                       subject: [String] = [], input: [String: JSONValue] = [:], read: Bool = false,
                       argumentNames: [String: [String]] = [:], argumentValues: [String: [String: JSONValue]] = [:],
                       argumentReferences: [String: ArgumentReference] = [:],
                       irreversible: Bool = false, reach: ToolReach = .agent, capabilities: CapabilitySet = [.safeRead, .toolCall],
                       screen: Bool = false, warn: String = "", brief: String = "", opening: String = "", versionExempt: Bool = false,
                       readWhen: [String: JSONValue] = [:], advisory: Bool = false, lifecycle: CapabilityLifecycle.Action? = nil,
                       proves: String? = nil, answer: [String] = [], whole: [String: [String: JSONValue]] = [:],
                       looked: Set<String> = []) throws -> AppAction {
        let schema = AppActions.foldSchemas[tool]
        let names = ToolNameAliases.doorArgNames[tool] ?? [:]
        func door(_ arg: String) -> String {
            let end = arg.firstIndex { $0 == "?" || $0 == ":" } ?? arg.endIndex
            return (names[String(arg[..<end])] ?? String(arg[..<end])) + arg[end...]
        }
        let declaredArgs = try args?.map { $0.renaming(door) }
            ?? (schema.map { try ToolSignature.doorArgs($0.parametersJSON) } ?? []).map { .init(admitted: door($0)) }
        let contract = ActionCatalog.catalog.tools[tool]?.args
        let exposed = Set(declaredArgs.flatMap(\.names))
        let hostSubjects = (contract?.subject ?? []).map(door).filter(exposed.contains)
        let hostNames = Dictionary(uniqueKeysWithValues: (contract?.names ?? [:]).map { (door($0.key), $0.value) })
        let hostReferences = Dictionary(uniqueKeysWithValues: (contract?.references ?? [:]).map { (door($0.key), $0.value) })
        return AppAction(id ?? ToolNameAliases.appAction(tool) ?? tool, page,
                         label ?? schema.map { AppActions.firstSentence(ToolNameAliases.foldedProse($0.description)) } ?? tool,
                         declaredArgs, answers: answers,
                         ways: ways.isEmpty && input.isEmpty ? contract.map { DoorActionArguments.Way.declared(in: $0.schema) } ?? [] : ways,
                         examples: examples, subject: subject.isEmpty ? hostSubjects : subject.map(door),
                         irreversible: irreversible, reach: reach, capabilities: capabilities,
                         screen: screen, warn: warn, brief: brief, opening: opening, tool: tool, input: input,
                         read: read, argumentNames: hostNames.merging(argumentNames) { _, declared in declared }, argumentValues: argumentValues,
                         argumentReferences: hostReferences.merging(argumentReferences) { _, declared in declared },
                         versionExempt: versionExempt, readWhen: readWhen,
                         advisory: advisory, lifecycle: lifecycle, schema: schema, folded: true,
                         declaredSecrets: (contract?.secretArgs ?? []).map(door), proves: proves, answer: answer, whole: whole, looked: looked)
    }

    func holding(_ whose: WhoseWords) -> AppAction {
        var action = self
        action.whose = action.whose ?? whose
        return action
    }

    public var isPersonOwned: Bool { lever != nil }
    public var lever: AppActionBinding.Lever? {
        if case .person(let why, _, let asks, let freely, let name) = owner {
            AppActionBinding.Lever(why: why, asks: asks, freely: freely, name: name)
        } else { nil }
    }
    var reaches: ToolClass { read ? .read : folded ? schema?.toolClass ?? toolClass : toolClass }
    public var isFold: Bool { folded || authored }
    public var authored: Bool { partAction || ToolNameAliases.authoredTool(id) == tool }
    public var isCard: Bool { tool == "interaction_act" && input["target"] == nil }
    var isItemRead: Bool { tool == "app_page_read" && input["item"] != nil }

    public var secretArgs: [String] {
        arguments.secretArgs
    }

    public var binding: AppActionBinding {
        AppActionBinding(lever: lever, irreversible: irreversible, read: read, secretArgs: secretArgs,
                         boundArguments: { [self] given in
                             let schema = try arguments.projection(self).schema
                             return try AppActions.boundArguments(self, given, schema: schema).args
                         },
                         readWhen: readWhen, lifecycle: lifecycle, subject: subject, page: page,
                         tool: tool, fixedInput: input, rename: rename, folded: isFold, bundled: bundled,
                         descriptor: schema.map { ToolDescriptor(schema: $0, bucket:
                             ToolDispatcher.catalogBucket(forRegisteredToolNamed: tool) ?? AppToolExecutor.buckets[tool] ?? .unclassified) },
                         toolClass: toolClass, reach: reach, capabilities: capabilities, declaredArguments: Set(argSpecs.flatMap(\.names)),
                         voice: voice, whose: whose)
    }

    func readOnly(args: [String: JSONValue]) -> Bool {
        binding.readOnly(args: args) || AuthoredToolEffects.shellReadOnly(tool, input: args)
    }

    func saysWhole(_ key: String, in answer: [String: JSONValue]) -> Bool {
        guard let terms = wholeWhen[key] else { return false }
        return terms.allSatisfy { path, value in
            path.split(separator: ".").reduce(JSONValue.object(answer)) { $0.objectValue?[String($1)] ?? .null } == value
        }
    }

    var answersVerb: Bool { partAction && input["verb"] != nil }

    func effectFields(args: [String: JSONValue] = [:], result: [String: JSONValue] = [:]) -> [String: JSONValue] {
        var read = readOnly(args: args)
        var irreversible = irreversible
        let ability = (part != nil || authored) && !answersVerb
        if ability {
            var run = result
            while run["calls"] == nil, let nested = run["result"]?.objectValue { run = nested }
            if case .array(let calls)? = run["calls"] {
                irreversible = calls.contains { $0.objectValue?["irreversible"] == .bool(true) }
                read = calls.allSatisfy { $0.objectValue?["read_only"] == .bool(true) }
            }
        }
        return ["read_only": .bool(read), "irreversible": .bool(irreversible),
                "effect": .string(id == "ability.validate" ? "none"
                    : read ? "read" : ability ? "part" : irreversible ? "irreversible" : "write")]
    }

    var parameters: String { id == "record.read" ? RecordQuestion.guide : arguments.parameters(compact: false) }
    public var signature: String { args.isEmpty ? id : "\(id)(\(parameters))" }

    public var line: String { discoveryLine + answering }
    var discoveryLine: String {
        listed(label, warn: topics.isEmpty ? warn : "guide:\(id) for " + topics.map(\.name).joined(separator: ", "))
    }
    var briefLine: String { listed(brief.isEmpty ? label : brief, warn: reaches == .send ? warn : "") + answering }

    private func listed(_ label: String, warn: String) -> String {
        let choices = arguments.choices
        let summary = !choices.isEmpty && label.hasPrefix(choices + "\n") ? String(label.dropFirst(choices.count + 1)) : label
        var text = "\(id)(\(parameters)) \(summary)"
        if screen { text += " · screen" }
        if irreversible { text += " · irreversible" }
        if !warn.isEmpty { text += " · \(warn)" }
        if case .person(let why, let instead, let asks, let freely, _) = owner {
            text += (asks ? " · mine under Full Mac unless an untrusted voice steers; below it, the user's ask or card (Safe refuses): "
                : " · the user's: ") + why
                + (instead.map { ". Instead: \($0)" } ?? "")
            if !freely.isEmpty {
                text += ". Mine with " + freely.sorted { $0.key < $1.key }.map { $0.key + " " + ($0.value.scalarText ?? "") }
                    .joined(separator: ", ")
            }
        }
        return text
    }

    var answerForm: AnswerForm {
        if let returns { return returns }
        do { return try AnswerForm.of(answers) }
        catch {
            nativeLog("[door] what %@ answers could not be read: %@", id, error.localizedDescription)
            return .open
        }
    }

    var answering: String { ActionAnswers.line(self).map { " → " + $0 } ?? "" }

    private(set) var stopRead: (@Sendable ([String: JSONValue]) -> JSONValue)?

    func stopping(read: @escaping @Sendable ([String: JSONValue]) -> JSONValue) -> AppAction {
        var action = self
        action.stopRead = read
        return action
    }

    var argSpecs: [DoorActionArguments.Field] { arguments.fields }
}

extension [AppAction] {
    func holding(_ whose: WhoseWords) -> Self { map { $0.holding(whose) } }
}
