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

    /// Certify only a single, literal read command. Shell syntax, expansion, unknown programs and unknown flags retain write authority. The launch owner binds
    /// these words to system executables under read confinement.
    public static func shellReadOnlyWords(_ input: [String: JSONValue]) -> [String]? {
        let literal = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 /._-:=@%,+")
        guard case .string(let command)? = input["cmd"], !command.isEmpty,
              command.unicodeScalars.allSatisfy(literal.contains) else { return nil }
        var words = command.split(separator: " ").map(String.init)
        guard let first = words.first else { return nil }
        let paths = ["pwd": "/bin/pwd", "df": "/bin/df", "uname": "/usr/bin/uname",
                     "whoami": "/usr/bin/whoami", "uptime": "/usr/bin/uptime", "git": "/usr/bin/git"]
        let name = URL(fileURLWithPath: first).lastPathComponent
        guard let path = paths[name], first == name || first == path else { return nil }
        words[0] = path
        let args = Array(words.dropFirst())
        switch name {
        case "pwd": return args.allSatisfy { ["-L", "-P"].contains($0) } ? words : nil
        case "whoami", "uptime": return args.isEmpty ? words : nil
        case "df", "uname": return words // These programs have no mutating operation.
        case "git":
            guard let operation = args.first, ["log", "status", "diff", "show"].contains(operation) else { return nil }
            let flags: Set<String> = ["--oneline", "--stat", "--name-only", "--name-status", "--short", "--branch",
                "--porcelain", "--porcelain=v1", "--porcelain=v2", "--no-pager", "--no-ext-diff", "--no-textconv",
                "--staged", "--cached", "--patch", "--no-patch", "--all", "--decorate", "--no-decorate",
                "--reverse", "--no-merges", "--first-parent", "--", "-n", "-p", "-s", "-b"]
            // An operand names a revision or a path inside the working tree; git diff compares out-of-tree paths as plain files.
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

    /// Programs whose effect cannot be undone. A shell call whose command starts with one asks the user even under Full Mac (permanent deletion
    /// and macOS privacy resets are the user's). Only the first word counts: command text is never certified beyond it, so a deletion hidden inside a
    /// script or another program's arguments is not seen here.
    public static let irreversiblePrograms: Set<String> = ["rm", "rmdir", "srm", "unlink", "shred", "dd", "truncate", "tccutil", "diskutil"]

    public static func shellIrreversible(_ tool: String, input: [String: JSONValue]) -> Bool {
        guard ["shell", "bash"].contains(ToolNameAliases.canonical(tool)), case .string(let command)? = input["cmd"],
              let first = command.split(whereSeparator: \.isWhitespace).first else { return false }
        return irreversiblePrograms.contains(URL(fileURLWithPath: String(first)).lastPathComponent)
    }

    public static func shellReadOnly(_ tool: String, input: [String: JSONValue]) -> Bool {
        ["shell", "bash"].contains(ToolNameAliases.canonical(tool)) && shellReadOnlyWords(input) != nil
    }

    /// A watching part acts on its watched window under the same effect class as act.
    public static let handOperations: Set<String> = ["hand.click", "hand.double_click", "hand.right_click", "hand.move",
                                                     "hand.drag", "hand.key", "hand.hold", "hand.down", "hand.up"]
    public static let primitiveCapabilities: [String: CapabilitySet] = [
        "network.receive": [.safeRead, .networkRead],
        "network.connect": [.networkWrite], "network.listen": [.networkWrite],
        "network.accept": [.networkWrite], "network.close": [.networkWrite],
        "network.send": [.networkWrite, .externalSend],
        "network.websocket.open": [.networkWrite, .externalSend], "network.websocket.send": [.networkWrite, .externalSend],
        "network.websocket.receive": [.safeRead, .networkRead], "network.websocket.close": [.networkWrite, .externalSend],
        "fetch.sse.open": [.networkWrite, .externalSend], "fetch.sse.next": [.safeRead, .networkRead], "fetch.sse.close": [.networkWrite],
        "apps.call": [.applescript, .systemControl],
        PartOpenURLRequest.effect: [.shell, .appDataWrite],
        // The stem's file readers open a snapshot copy read-only; reach to the path is the part's declared readPaths.
        "files.query": [.safeRead], "files.mime": [.safeRead], "files.names": [.safeRead],
        "screen.watch": [.safeRead], "screen.next": [.safeRead], "frame.read": [.safeRead],
        "ax.query": [.safeRead],
        // Program start owns shell admission; later talk stays within it.
        "program.start": [.processSpawn, .shell], "program.send": [.processSpawn],
        "program.receive": [.safeRead], "program.close": [.processSpawn],
    ].merging(handOperations.map { ($0, [.macControl, .axInjection]) }) { $1 }

    private static let fetchOperations: Set<String> = ["fetch", "fetch.keyless", "fetch.secret"]
    public static func isPrimitiveEffect(_ operation: String) -> Bool {
        primitiveCapabilities[operation] != nil || fetchOperations.contains(operation)
    }

    public static func appReadOnly(_ args: [String: JSONValue]) -> Bool {
        // Read-only script declarations are enforced per event by MacControl's send callback before the event reaches the app.
        if case .string? = args["script"] { return args["read_only"] == .bool(true) }
        return args["script"] == nil && (args["dictionary"] == .bool(true) || args["event_class"] == .string("core")
            && [.string("getd"), .string("cnte"), .string("doex")].contains(args["event_id"] ?? .null))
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
        if fetchOperations.contains(operation) {
            let method = arguments?.stringFields["method"]?.uppercased() ?? "GET"
            let read = args["read"] == .bool(true)
                || ["GET", "HEAD"].contains(method) && args["body"] == nil && args["body_base64"] == nil && args["multipart"] == nil
            if operation == "fetch.secret" || operation == "fetch" && !Keyring.names(in: arguments ?? .null).isEmpty {
                return ("fetch.secret", read ? [.safeRead, .networkRead, .secrets] : [.networkWrite, .externalSend, .secrets])
            }
            return ("fetch.keyless", read
                ? [.networkPublic, .safeRead, .networkRead] : [.networkPublic, .networkWrite, .externalSend])
        }
        if ["network.websocket.open", "network.websocket.send", "fetch.sse.open"].contains(operation),
           !Keyring.names(in: arguments ?? .null).isEmpty {
            return (operation, (primitiveCapabilities[operation] ?? [.destructive]).union([.secrets]))
        }
        return (operation, primitiveCapabilities[operation] ?? [.destructive])
    }
}
