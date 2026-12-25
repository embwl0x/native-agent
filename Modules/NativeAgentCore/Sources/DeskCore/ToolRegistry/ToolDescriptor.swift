import Synchronization
import os
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDescriptor.swift` | `ToolDescriptor`, `AppActionBinding`: one call/effect declaration |


public enum ChatToolCatalogBucket: String, CaseIterable, Sendable {
    case shell
    case system
    case macControl = "mac-control"
    case macIntegration = "mac-integration"
    case fileOps = "file-ops"
    case alwaysOn = "always-on"
    case browser
    case core
    case unclassified
}

public struct ToolDescriptor: Sendable {
    public let schema: LLMToolSchema
    public let bucket: ChatToolCatalogBucket

    public init(schema: LLMToolSchema, bucket: ChatToolCatalogBucket) {
        self.schema = schema
        self.bucket = bucket
    }

    public var name: String { schema.name }
}

public struct AppActionBinding: Sendable {
    public let tool: String
    public let fixedInput: [String: JSONValue]
    public let rename: [String: String]
    public let folded: Bool
    public let bundled: Bool
    public let descriptor: ToolDescriptor?
    public struct Lever: Sendable, Equatable {
        public let why: String
        public let asks: Bool
        public let freely: [String: JSONValue]
        public let name: String
        public init(why: String, asks: Bool, freely: [String: JSONValue] = [:], name: String = "") {
            self.why = why; self.asks = asks; self.freely = freely; self.name = name
        }
        public func holds(_ args: [String: JSONValue]) -> Bool {
            freely.isEmpty || !freely.allSatisfy { args[$0.key] == $0.value }
        }
    }
    public var lever: Lever?
    public var isPersonOwned: Bool { lever != nil }
    public let irreversible: Bool
    public var read: Bool
    public let readWhen: [String: JSONValue]
    public let secretArgs: [String]
    public let boundArguments: @Sendable ([String: JSONValue]) throws -> [String: JSONValue]
    public let lifecycle: CapabilityLifecycle.Action?
    public let toolClass: ToolClass
    public let reach: ToolReach
    public let capabilities: CapabilitySet
    public let subject: [String]
    public let page: String
    public let declaredArguments: Set<String>
    public let voice: Bool
    package let whose: WhoseWords?

    public init(lever: Lever?, irreversible: Bool, read: Bool, secretArgs: [String],
                boundArguments: @escaping @Sendable ([String: JSONValue]) throws -> [String: JSONValue], readWhen: [String: JSONValue] = [:],
                lifecycle: CapabilityLifecycle.Action? = nil, subject: [String] = [], page: String = "",
                tool: String = "", fixedInput: [String: JSONValue] = [:], rename: [String: String] = [:],
                folded: Bool = false, bundled: Bool = false, descriptor: ToolDescriptor? = nil, toolClass: ToolClass = .write,
                reach: ToolReach = .agent, capabilities: CapabilitySet? = nil, declaredArguments: Set<String> = [], voice: Bool = false,
                whose: WhoseWords? = nil) {
        self.tool = tool; self.fixedInput = fixedInput; self.rename = rename; self.folded = folded; self.bundled = bundled; self.descriptor = descriptor
        self.voice = voice
        self.whose = whose
        self.lever = lever; self.irreversible = irreversible; self.read = read
        self.secretArgs = secretArgs; self.readWhen = readWhen
        self.boundArguments = boundArguments
        self.lifecycle = lifecycle
        self.subject = subject
        self.page = page
        self.declaredArguments = declaredArguments
        self.toolClass = toolClass
        self.reach = reach
        self.capabilities = capabilities ?? (toolClass == .read ? toolClass.baseCapabilities : toolClass.baseCapabilities.union(.appDataWrite))
    }

    public static func faceLink(_ tool: String, input: JSONValue) -> String? {
        guard case .object(let given) = input else { return nil }
        if tool == "app", given["action"] == nil {
            return link(page: given["page"]?.stringValue, item: given["item"]?.stringValue)
        }
        let call = ToolNameAliases.shown(tool, input: input)
        guard let binding = declaredBinding(ToolNameAliases.appAction(call.name) ?? call.name), !binding.subject.isEmpty,
              case .object(let fields) = call.input else { return nil }
        let args = (try? binding.boundArguments(fields)) ?? fields
        func value(_ name: String) -> String? { (args[name] ?? binding.rename[name].flatMap { args[$0] })?.stringValue }
        if binding.page == "*" { return link(page: value("page"), item: value("item")) }
        return link(page: binding.page, item: binding.subject.lazy.compactMap(value).first)
    }

    package static func link(page: String?, item: String?) -> String? {
        guard let page = page?.trimmingCharacters(in: .whitespacesAndNewlines), !page.isEmpty, page != "*" else { return nil }
        let item = item?.trimmingCharacters(in: .whitespacesAndNewlines)
        return "page:" + page + (item.map { $0.isEmpty ? "" : "/" + $0 } ?? "")
    }

    package var isOwnKeeping: Bool {
        voice || ["desk", "agents", "personality"].contains(page) && tool != "piece_change" || page == "inbox" && !irreversible
            || !CapabilitySet([.ledgerWrite, .memoryWrite, .organismStateWrite]).isDisjoint(with: descriptor?.schema.capabilities ?? capabilities)
    }

    public var mayRead: Bool { toolClass == .read || (!readWhen.isEmpty && Self.builtInToolName(tool)) }

    public func readOnly(args: [String: JSONValue]) -> Bool {
        mayRead && (read || (!readWhen.isEmpty && readWhen.allSatisfy { (args[$0.key] ?? .null) == $0.value }))
    }

    public typealias PartLookup = @Sendable (String, Turn?) throws -> AppActionBinding?
    package enum Parts: TurnPart {
        package static let unset: PartLookup? = nil
    }

    private struct Index: Sendable {
        let actions: [String: AppActionBinding]
        let byTool: [String: [String]]
        let argumentNames: (all: Set<String>, secret: Set<String>)
        let secretActionIDs: [String]

        init(_ actions: [String: AppActionBinding]) {
            self.actions = actions
            var grouped: [String: [String]] = [:]
            var names = Set<String>(), secrets = Set<String>(), ids: [String] = []
            for (id, binding) in actions {
                grouped[binding.tool.lowercased(), default: []].append(id)
                names.formUnion(binding.declaredArguments)
                secrets.formUnion(binding.secretArgs)
                if !binding.secretArgs.isEmpty { ids.append(id) }
            }
            byTool = grouped
            argumentNames = (names, secrets)
            secretActionIDs = ids
        }
    }

    private struct Declarations: Sendable {
        let index: Result<Index, any Error>
        let tool: @Sendable (String) -> ToolDescriptor?
    }
    private static let namespace = Mutex<Declarations?>(nil)

    package static func bind(actions: Result<[String: AppActionBinding], any Error>, tool: @escaping @Sendable (String) -> ToolDescriptor?) {
        let declarations = Declarations(index: actions.map(Index.init), tool: tool)
        namespace.withLock {
            precondition($0 == nil, "The executable's tool declarations were already bound.")
            $0 = declarations
        }
    }

    private static var declarations: Declarations {
        get throws {
            guard let declarations = namespace.withLock({ $0 }) else {
                throw ToolFailureError("The executable's tool declarations have not been bound.", effects: .none, owner: "action catalog")
            }
            return declarations
        }
    }

    private static func projected<Value>(_ read: () throws -> Value?) -> Value? {
        do { return try read() }
        catch {
            Logger(subsystem: "NativeAgent", category: "ToolRegistry").error("\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func descriptor(_ name: String) -> ToolDescriptor? {
        projected { try declarations.tool(ToolNameAliases.canonical(name)) }
    }

    public static func builtInToolName(_ tool: String) -> Bool { descriptor(tool) != nil }
    public static func declaredClass(_ tool: String) -> ToolClass? { descriptor(tool)?.schema.toolClass }
    public static func declaredSchema(_ tool: String) -> LLMToolSchema? { descriptor(tool)?.schema }
    public static func declaredBucket(_ tool: String) -> ChatToolCatalogBucket? { descriptor(tool)?.bucket }

    public static func bindsTool(_ tool: String) -> Bool {
        let name = tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return projected { try declarations.index.get().byTool[name] } != nil
    }

    public static func action(tool: String = "app", input: [String: JSONValue], turn: Turn?,
        catalog: [String: AppActionBinding]? = nil, parts: PartLookup? = nil) throws -> AppActionBinding? {
        let id: String
        if tool == "app", case .string(let action)? = input["action"] { id = action }
        else if let action = ToolNameAliases.appAction(tool, input: input) { id = action }
        else if let verb = try answeredVerb(tool: tool, input: input, turn: turn, catalog: catalog, parts: parts) { id = verb }
        else { return nil }
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard var policy = try binding(key, turn: turn, catalog: catalog, parts: parts) else { return nil }
        let args: [String: JSONValue] = if tool == "app", case .object(let args)? = input["args"] { args } else { input }
        policy.read = policy.readOnly(args: args)
        if let lever = policy.lever, !lever.holds(args) { policy.lever = nil }
        return policy
    }

    public static func answeredVerb(tool: String, input: [String: JSONValue], turn: Turn?, catalog: [String: AppActionBinding]? = nil, parts: PartLookup? = nil) throws -> String? {
        guard case .string(let verb)? = input["verb"], let answered = try binding(verb, turn: turn, catalog: catalog, parts: parts),
              answered.tool == tool, answered.fixedInput["verb"] == .string(verb) else { return nil }
        return verb
    }

    public func arguments(_ args: [String: JSONValue]) -> [String: JSONValue] {
        var call: [String: JSONValue] = [:]
        for key in args.keys.sorted() {
            let name = rename[key] ?? key
            if name != key, rename[name] == nil, let other = args[name], other != args[key] { call[key] = args[key] } else { call[name] = args[key] }
        }
        return call.merging(fixedInput) { _, fixed in fixed }
    }

    public static func declaredBinding(_ id: String) -> AppActionBinding? {
        projected { try declarations.index.get().actions[ToolNameAliases.actionKey(id)] }
    }

    public static func binding(_ id: String, turn: Turn?, catalog: [String: AppActionBinding]? = nil, parts: PartLookup? = nil) throws -> AppActionBinding? {
        let key = ToolNameAliases.actionKey(id)
        guard !key.isEmpty else { return nil }
        if let saved = try declarations.index.get().actions[key] { return saved }
        if let catalog { return catalog[key] }
        guard let read = turn?[Parts.self] ?? parts else {
            throw ToolFailureError("This call has no action catalog for its data root.", effects: .none, owner: "action catalog",
                instruction: "Make this call from a turn with its originating action catalog.", recovery: .correctArguments)
        }
        return try read(key, turn)
    }

    static func actionID(tool: String, input: [String: JSONValue]) -> String? {
        guard let index = projected({ try declarations.index.get() }), let ids = index.byTool[tool.lowercased()] else { return nil }
        var selected: String?
        var most = -1
        for id in ids {
            guard let binding = index.actions[id], binding.tool == tool, binding.fixedInput.count >= most,
                  binding.fixedInput.allSatisfy({ input[$0.key] == $0.value }) else { continue }
            selected = binding.fixedInput.count == most ? nil : id
            most = binding.fixedInput.count
        }
        return selected
    }

    static var argumentNames: (all: Set<String>, secret: Set<String>) {
        get throws { try declarations.index.get().argumentNames }
    }

    static var secretActionIDs: [String] {
        get throws { try declarations.index.get().secretActionIDs }
    }
}
