import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AuthoredToolEffects.swift` | Profile and execute authored effects through their admission contracts |

public struct AuthoredEffectOptions: Sendable {
    public var admissionOnly: Bool
    public init(admissionOnly: Bool = false) { self.admissionOnly = admissionOnly }
}

public struct AuthoredEffectExecutor: Sendable {
    public let call: (tool: String, perform: @Sendable () async throws -> JSONValue)
    public init(tool: String, perform: @escaping @Sendable () async throws -> JSONValue) {
        call = (tool, perform)
    }
}

public enum AuthoredToolEffects {

    public static func shellReadOnlyWords(_ input: [String: JSONValue]) -> [String]? {
        let literal = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 /._-:=@%,+")
        guard case .string(let command)? = input["cmd"], !command.isEmpty,
              command.unicodeScalars.allSatisfy(literal.contains) else { return nil }
        var words = command.split(separator: " ").map(String.init)
        guard let first = words.first else { return nil }
        let paths = ["pwd": "/bin/pwd", "df": "/bin/df", "uname": "/usr/bin/uname",
                     "whoami": "/usr/bin/whoami", "uptime": "/usr/bin/uptime", "git": "/usr/bin/git",
                     "lsof": "/usr/sbin/lsof", "pgrep": "/usr/bin/pgrep", "id": "/usr/bin/id", "sw_vers": "/usr/bin/sw_vers",
                     "vm_stat": "/usr/bin/vm_stat", "which": "/usr/bin/which", "date": "/bin/date",
                     "hostname": "/bin/hostname", "sysctl": "/usr/sbin/sysctl"]
        let name = URL(fileURLWithPath: first).lastPathComponent
        guard let path = paths[name], first == name || first == path else { return nil }
        words[0] = path
        let args = Array(words.dropFirst())
        switch name {
        case "pwd": return args.allSatisfy { ["-L", "-P"].contains($0) } ? words : nil
        case "whoami", "uptime": return args.isEmpty ? words : nil
        case "df", "uname", "lsof", "pgrep", "id", "sw_vers", "vm_stat", "which": return words
        case "date": return args.allSatisfy { $0.hasPrefix("+") || $0 == "-u" } ? words : nil
        case "hostname": return args.allSatisfy { ["-s", "-f"].contains($0) } ? words : nil
        case "sysctl": return args.contains { $0.contains("=") || $0.hasPrefix("-") && $0.contains("w") } ? nil : words
        case "git":
            guard let operation = args.first, ["log", "status", "diff", "show"].contains(operation) else { return nil }
            let flags: Set<String> = ["--oneline", "--stat", "--name-only", "--name-status", "--short", "--branch",
                "--porcelain", "--porcelain=v1", "--porcelain=v2", "--no-pager", "--no-ext-diff", "--no-textconv",
                "--staged", "--cached", "--patch", "--no-patch", "--all", "--decorate", "--no-decorate",
                "--reverse", "--no-merges", "--first-parent", "--", "-n", "-p", "-s", "-b"]
            guard args.dropFirst().allSatisfy({ arg in
                arg.hasPrefix("-") || !(arg.hasPrefix("/") || arg.hasPrefix("~") || arg == ".." || arg.hasPrefix("../") || arg.contains("/../"))
            }) else { return nil }
            guard args.dropFirst().allSatisfy({ arg in
                !arg.hasPrefix("-") || flags.contains(arg)
                    || arg.dropFirst().allSatisfy(\.isNumber) && arg.count > 1
                    || arg.hasPrefix("-n") && arg.count > 2 && arg.dropFirst(2).allSatisfy(\.isNumber)
                    || ["--max-count=", "--since=", "--until=", "--format=", "--pretty="].contains(where: arg.hasPrefix)
            }) else { return nil }
            return words
        default: return nil
        }
    }

    public static let removingPrograms: Set<String> = ["rm", "rmdir", "srm", "unlink"]
    public static let irreversiblePrograms = removingPrograms.union(["shred", "dd", "truncate", "tccutil", "diskutil"])

    private static func shellCommand(_ tool: String, input: [String: JSONValue]) -> String? {
        ["shell", "bash"].contains(ToolNameAliases.canonical(tool)) ? input["cmd"]?.stringValue : nil
    }

    private static func program(_ command: some StringProtocol) -> String? {
        command.split(whereSeparator: \.isWhitespace).first.map { URL(fileURLWithPath: String($0)).lastPathComponent }
    }

    private static func shellProgram(_ tool: String, input: [String: JSONValue]) -> String? {
        shellCommand(tool, input: input).flatMap { program($0) }
    }

    public static func shellIrreversible(_ tool: String, input: [String: JSONValue]) -> Bool {
        guard let command = shellCommand(tool, input: input), let first = program(command), irreversiblePrograms.contains(first) else { return false }
        return !clearsScratch(command)
    }

    private static func clearsScratch(_ command: String) -> Bool {
        ShellWords.commands(in: command).allSatisfy { step in
            guard let program = step.words.first.flatMap(program), irreversiblePrograms.contains(program) else { return true }
            return removingPrograms.contains(program) && !step.isCut
                && step.words.dropFirst().allSatisfy { $0.hasPrefix("-") || isScratch($0) }
        }
    }

    private static func isScratch(_ word: String) -> Bool {
        let named = URL(fileURLWithPath: word), inside = named.deletingLastPathComponent()
        guard DeskThing.isScratch(word), DeskThing.isScratch(named.path), !word.contains(".."), !word.contains(where: { "$`{}".contains($0) }),
              !inside.path.contains(where: { "*?[".contains($0) }), named.lastPathComponent.first.map({ "*?[".contains($0) }) != true else { return false }
        return DeskThing.isScratch((word.hasSuffix("/") ? named : inside).resolvingSymlinksInPath().path + "/")
    }

    static func shellRemoves(_ tool: String, input: [String: JSONValue]) -> Bool {
        shellProgram(tool, input: input).map(removingPrograms.contains) == true
    }

    public static func shellReadOnly(_ tool: String, input: [String: JSONValue]) -> Bool {
        ["shell", "bash"].contains(ToolNameAliases.canonical(tool)) && shellReadOnlyWords(input) != nil
    }

    public static let handOperations: Set<String> = ["hand.click", "hand.double_click", "hand.right_click", "hand.move",
                                                     "hand.drag", "hand.key", "hand.hold", "hand.down", "hand.up"]
    private static let sseOpenCapabilities: CapabilitySet = [.networkWrite, .externalSend]

    public static let primitiveCapabilities: [String: CapabilitySet] = [
        "network.receive": [.safeRead, .networkRead],
        "network.connect": [.networkWrite], "network.listen": [.networkWrite],
        "network.accept": [.networkWrite], "network.close": [.networkWrite],
        "network.send": [.networkWrite, .externalSend],
        "network.websocket.open": [.networkWrite, .externalSend], "network.websocket.send": [.networkWrite, .externalSend],
        "network.websocket.receive": [.safeRead, .networkRead], "network.websocket.close": [.networkWrite, .externalSend],
        "fetch.sse.open": sseOpenCapabilities, "fetch.sse.next": [.safeRead, .networkRead], "fetch.sse.close": [.networkWrite],
        "apps.call": [.applescript, .systemControl],
        PartOpenURLRequest.effect: [.shell, .appDataWrite],
        "files.query": [.safeRead], "files.mime": [.safeRead], "files.names": [.safeRead],
        "screen.watch": [.safeRead], "screen.next": [.safeRead], "frame.read": [.safeRead],
        "ax.query": [.safeRead],
        "program.start": [.processSpawn, .shell], "program.send": [.processSpawn],
        "program.receive": [.safeRead], "program.close": [.processSpawn],
    ].merging(handOperations.map { ($0, [.macControl, .axInjection]) }) { $1 }

    private static let fetchOperations: Set<String> = ["fetch", "fetch.keyless", "fetch.secret"]
    public static func isPrimitiveEffect(_ operation: String) -> Bool {
        primitiveCapabilities[operation] != nil || fetchOperations.contains(operation)
    }

    package static func whose(_ operation: String) -> WhoseWords {
        switch String(operation.prefix { $0 != "." }) {
        case "fetch": .page
        case "network": primitiveCapabilities[operation]?.contains(.safeRead) == true ? .others("connection") : .own
        case "files": .file
        case "apps", "ax", "screen", "frame": .app
        case "program": .output(of: [])
        case "hand", "model", "part", "app", "shell": .own
        default: .undeclared
        }
    }

    public static func needsLiveRun(_ operation: String) -> Bool {
        primitiveCapabilities[operation] != nil || operation.hasPrefix("fetch.")
    }

    public static func appReadOnly(_ args: [String: JSONValue]) -> Bool {
        if case .string? = args["script"] { return args["read_only"] == .bool(true) }
        return args["script"] == nil && (args["dictionary"] == .bool(true) || args["event_class"] == .string("core")
            && [.string("getd"), .string("cnte"), .string("doex")].contains(args["event_id"] ?? .null))
    }

    package static func fetchEffect(_ args: [String: JSONValue], streaming: Bool = false) -> (keepsRecord: Bool, capabilities: CapabilitySet) {
        let method = (args["method"]?.stringValue ?? "GET").uppercased()
        let noBody = args["body"] == nil && args["body_base64"] == nil && args["multipart"] == nil
        let bodyless = ["GET", "HEAD"].contains(method) && noBody
        let readOnlyRequest = (!streaming && args["read"] == .bool(true)) || bodyless
        let capabilities: CapabilitySet = if streaming {
            sseOpenCapabilities
        } else if readOnlyRequest {
            [.safeRead, .networkRead]
        } else {
            [.networkWrite, .externalSend]
        }
        return (!bodyless, capabilities)
    }

    public static func primitiveEffect(_ operation: String, arguments: JSONValue?) -> (tool: String, capabilities: CapabilitySet) {
        let operation = operation == PartOpenURLRequest.operation ? PartOpenURLRequest.effect : operation
        let args: [String: JSONValue] = if case .object(let fields)? = arguments { fields } else { [:] }
        if operation == "apps.call", case .object(let args)? = arguments, appReadOnly(args) {
            return (operation, [.safeRead, .applescript])
        }
        if operation == PartOpenURLRequest.effect,
           let arguments, let request = try? PartOpenURLRequest(arguments), request.classification == .standard {
            return (operation, [.appDataWrite])
        }
        let streaming = operation == "fetch.sse.open"
        if streaming || fetchOperations.contains(operation) {
            let effect = fetchEffect(args, streaming: streaming)
            let usesSecrets = !Keyring.names(in: arguments ?? .null).isEmpty
            if streaming {
                return (operation, usesSecrets ? effect.capabilities.union([.secrets]) : effect.capabilities)
            }
            if operation == "fetch.secret" || (operation == "fetch" && usesSecrets) {
                return ("fetch.secret", effect.capabilities.union([.secrets]))
            }
            return ("fetch.keyless", effect.capabilities.union([.networkPublic]))
        }
        if ["network.websocket.open", "network.websocket.send"].contains(operation),
           !Keyring.names(in: arguments ?? .null).isEmpty {
            return (operation, (primitiveCapabilities[operation] ?? [.destructive]).union([.secrets]))
        }
        return (operation, primitiveCapabilities[operation] ?? [.destructive])
    }
}
