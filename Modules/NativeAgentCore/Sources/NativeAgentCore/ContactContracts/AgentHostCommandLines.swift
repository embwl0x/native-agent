import CoreFoundation
import Dispatch
import Synchronization
import CryptoKit
import Darwin
import Foundation
import Security

// Blueprint: | `AgentHostCommandLines.swift` | `AgentHostCommandLines`: CLI contracts and scrubbed launches |

public struct AgentHostCommandLine: Sendable, Equatable, Codable {
    public static let messagePlaceholder = "{{message}}"
    public static let sessionPlaceholder = "{{session}}"
    public static let replyFilePlaceholder = "{{reply_file}}"
    public static let sessionNamePlaceholder = "{{session_name}}"

    public let executable: String
    public let arguments: [String]
    public let continuation: [String]
    public let replyFileName: String?
    public let capturesThreadID: Bool
    public let jsonResultReply: Bool
    public let resultFields: [String: String]?
    public let automaticMCPProbe: Bool
    public let stream: Stream?
    public let permissionFlags: PermissionFlags?
    public let timeoutSeconds: Int
    public let documentation: String
    public let minimumVersion: String?

    public var continuesConversations: Bool { !continuation.isEmpty }

    public func versionFailure(program: String, reported: String?) -> String? {
        guard let minimumVersion else { return nil }
        guard let found = reported?.range(of: #"\d+(\.\d+)+"#, options: .regularExpression).map({ String(reported![$0]) }) else {
            return """
                \(program)'s version could not be read (\(program) --version), so whether it takes this recipe's flags (from \(minimumVersion)) is unknown. \
                Update \(program), then Agents > Verify. Nothing was sent.
                """
        }
        let have = found.split(separator: ".").compactMap { Int($0) }, need = minimumVersion.split(separator: ".").compactMap { Int($0) }
        guard have.lexicographicallyPrecedes(need) else { return nil }
        return """
            \(program) is \(found); this connection needs \(minimumVersion) or newer (\(documentation)). Update \(program), then Agents > Verify. Nothing was \
            sent.
            """
    }

    public func interpretOutput(stdout: String, expected: String? = nil) -> (reply: String?, failure: String?, threadID: String?) {
        if jsonResultReply {
            guard let fields = resultFields, let object = resultObject(stdout) else { return (nil, nil, nil) }
            let identity = capturesThreadID ? fields["session"].flatMap { object[$0] as? String }
                .flatMap { UUID(uuidString: $0) }?.uuidString.lowercased() : nil
            let confirmed = expected == nil || identity == expected?.lowercased() ? identity : nil
            guard let reply = fields["reply"], let status = fields["status"],
                  let success = fields["success"] else { return (nil, nil, confirmed) }
            let text = object[reply] as? String
            if object[status] as? String != success || fields["error"].map({ object[$0] as? Bool != false }) == true {
                let errors = fields["errors"].flatMap { object[$0] as? [String] } ?? []
                let ending = (object[status] as? String).flatMap { $0 == success ? nil : $0 }
                return (nil, ([ending, text].compactMap { $0 } + errors).joined(separator: "\n"), confirmed)
            }
            return (text, nil, confirmed)
        }
        guard capturesThreadID else { return (nil, nil, nil) }
        var found: String?
        for line in stdout.split(separator: "\n") {
            guard let data = String(line).data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  event["type"] as? String == "thread.started" else { continue }
            guard let raw = event["thread_id"] as? String,
                  let uuid = UUID(uuidString: raw) else { return (nil, nil, nil) }
            let value = uuid.uuidString.lowercased()
            if let found, found != value { return (nil, nil, nil) }
            if let expected, value != expected.lowercased() { return (nil, nil, nil) }
            found = value
        }
        return (nil, nil, found)
    }

    private func resultObject(_ stdout: String) -> [String: Any]? {
        guard let data = stdout.data(using: .utf8), data.count <= 16 * 1024 * 1024 else { return nil }
        if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if stream == .antigravity, object["event"] as? String == "result" {
                return object["result"] as? [String: Any]
            }
            return object
        }
        guard stream != nil else { return nil }
        let results = Self.events(stdout).filter { $0["event"] as? String == "result" }
        return results.count == 1 ? results[0]["result"] as? [String: Any] : nil
    }

    private static func events(_ stdout: String) -> [[String: Any]] {
        stdout.split(separator: "\n").compactMap { line in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        }
    }

    public enum Stream: String, Sendable, Equatable, Codable, CaseIterable {
        case antigravity
        case codex
    }

    public enum PermissionFlags: String, Sendable, Equatable, Codable, CaseIterable {
        case codex
        case claude
    }

    public enum StreamEvent: Sendable, Equatable {
        case text(String, whole: Bool)
        case note(String)
        case activity
    }

    public func streamEvent(line: String) -> (retain: Bool, event: StreamEvent?) {
        guard let stream else { return (jsonResultReply, nil) }
        guard let event = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return (false, nil) }
        switch stream {
        case .antigravity:
            let retain = event["event"] as? String == "result"
            if event["event"] as? String == "step_update",
               let step = event["step_update"] as? [String: Any], step["step_type"] as? String == "agent_response",
               let text = step["text_delta"] as? String { return (retain, .text(text, whole: false)) }
            return (retain, .activity)
        case .codex:
            let retain = event["type"] as? String == "thread.started"
            guard let item = event["item"] as? [String: Any] else { return (retain, .activity) }
            if event["type"] as? String == "item.completed", item["type"] as? String == "agent_message",
               let text = item["text"] as? String { return (retain, .text(text, whole: true)) }
            if event["type"] as? String == "item.started", let command = item["command"] as? String { return (retain, .note(command)) }
            return (retain, .activity)
        }
    }

    public func argv(message: String, session: String?, resuming: Bool, replyFilePath: String?,
                     sessionName: () -> String) -> [String] {
        let template = (resuming && continuesConversations) ? continuation : arguments
        let name = template.contains(Self.sessionNamePlaceholder) ? sessionName() : ""
        return template.map { argument in
            switch argument {
            case Self.messagePlaceholder: return message
            case Self.sessionPlaceholder: return session ?? ""
            case Self.replyFilePlaceholder: return replyFilePath ?? ""
            case Self.sessionNamePlaceholder: return name
            default:
                if argument.hasSuffix("=" + Self.messagePlaceholder) {
                    return String(argument.dropLast(Self.messagePlaceholder.count)) + message
                }
                return argument
            }
        }
    }
}

public enum AgentHostLaunches: TurnPart {
    public typealias Launch = (acp: AgentHostACP?, commandLine: AgentHostCommandLine?)
    public typealias Reader = @Sendable (String) throws -> Bool
    public static let unset: Reader? = nil

    public static func messagesByCommand(agent: String, dataRoot: URL, turn: Turn?) throws -> Bool {
        guard let turn, turn.dataRoot.standardizedFileURL.path == dataRoot.standardizedFileURL.path, let read = turn[Self.self] else {
            throw ToolFailureError("This turn has no contact effect reader for this data root.", effects: .none,
                owner: "Agent contacts", code: "agent_profile_unavailable",
                instruction: "Repair runtime assembly before sending to another agent.")
        }
        return try read(agent)
    }
}

public enum AgentHostCommandLines {
    public static var loginEnvironment: Result<[String: String], ToolFailureError> {
        loginRead.withLock { held in
            if let (result, at) = held {
                if case .success = result { return result }
                if Date().timeIntervalSince(at) < 30 { return result }
            }
            let result = readLoginEnvironment()
            held = (result, Date())
            return result
        }
    }

    private static let loginRead = Mutex<(Result<[String: String], ToolFailureError>, Date)?>(nil)

    private static func readLoginEnvironment() -> Result<[String: String], ToolFailureError> {
        let shell = getpwuid(getuid()).flatMap { unsafe $0.pointee.pw_shell }.map { unsafe String(cString: $0) } ?? ""
        func refused(_ reason: String) -> Result<[String: String], ToolFailureError> {
            let files = shell.hasSuffix("/zsh") ? "~/.zshenv, ~/.zprofile, ~/.zshrc, ~/.zlogin" : "\(shell)'s login startup files"
            return .failure(ToolFailureError("Login shell \(shell): \(reason). Repair its startup files; the app reads PATH again within 30 seconds.",
                effects: .none, owner: "login shell \(shell) startup files",
                tap: "Repair \(files); the app reads PATH again within 30 seconds", personDecides: true))
        }
        guard shell.hasPrefix("/"), access(shell, X_OK) == 0 else { return refused("the account's shell is not executable") }
        let process = ManagedProcess(), output = Pipe(), exited = DispatchSemaphore(value: 0)
        let bytes = Mutex(Data())
        process.executableURL = URL(fileURLWithPath: shell)
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.arguments = ["-ilc", "printf '\\0%s\\0' \"$PATH\""]
        process.environment = baseEnvironment()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in exited.signal() }
        do {
            let drain = try ProcessPipeDrain(handle: output.fileHandleForReading) { chunk in
                bytes.withLock { if $0.count < 1024 * 1024 { $0.append(chunk) } }
            }
            defer { drain.stopAndWait() }
            try process.run()
            try? output.fileHandleForWriting.close()
            if exited.wait(timeout: .now() + 3) == .timedOut {
                ProcessTreeReaper.quiesceAndKill(process.groupSnapshot)
                return refused(process.terminationError ?? "PATH did not return within three seconds; process-group settlement remains in progress")
            }
            drain.stopAndWait()
            if let failure = process.terminationError { return refused(failure) }
            let fields = bytes.withLock { $0.split(separator: 0, omittingEmptySubsequences: false) }
            guard process.terminationStatus == 0, fields.count >= 3,
                  let path = String(data: Data(fields[1]), encoding: .utf8), !path.isEmpty else { return refused("no readable PATH returned") }
            var environment = baseEnvironment()
            environment["PATH"] = path
            return .success(environment)
        } catch { return refused(error.localizedDescription) }
    }

    public static func resolveExecutable(_ name: String) -> String? {
        resolveExecutable(name, directories: [],
                          home: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    public static func resolveCommand(_ command: String) -> String? {
        resolveCommand(command, environment: try? loginEnvironment.get())
    }

    package static func resolveCommand(_ command: String, environment: @autoclosure () -> [String: String]?) -> String? {
        guard command.hasPrefix("/") else {
            return resolveExecutable(command, directories: [], home: FileManager.default.homeDirectoryForCurrentUser.path, environment: environment())
        }
        return resolveAbsoluteCommand(command)
    }

    private static func resolveAbsoluteCommand(_ command: String) -> String? {
        let path = URL(fileURLWithPath: command).resolvingSymlinksInPath().path
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && access(path, X_OK) == 0 ? path : nil
    }

    public static func identity(ofExecutable path: String) -> String? {
        var code: SecStaticCode?
        var info: CFDictionary?
        if unsafe SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
           unsafe SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
           let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data {
            return "cdhash:" + unique.map { String(format: "%02x", $0) }.joined()
        }
        guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return "sha256:" + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    public static func resolveExecutable(_ name: String, directories: [String], home: String) -> String? {
        resolveExecutable(name, directories: directories, home: home, environment: try? loginEnvironment.get())
    }

    private static func resolveExecutable(_ name: String, directories: [String], home: String,
                                          environment: @autoclosure () -> [String: String]?) -> String? {
        guard !name.isEmpty, !name.contains("/"), let path = environment()?["PATH"] else { return nil }
        for directory in directories + path.components(separatedBy: ":") {
            let expanded = directory.hasPrefix("~/") ? home + String(directory.dropFirst()) : directory
            guard expanded.hasPrefix("/") else { continue }
            if let path = resolveAbsoluteCommand(expanded + "/" + name) { return path }
        }
        return nil
    }

    private static func baseEnvironment() -> [String: String] {
        let source = ProcessInfo.processInfo.environment
        var scrubbed: [String: String] = [:]
        for name in ["PATH", "HOME", "USER", "LANG", "TMPDIR", "TERM"] {
            if let value = source[name] { scrubbed[name] = value }
        }
        for (name, value) in source where name.hasPrefix("LC_") { scrubbed[name] = value }
        return scrubbed
    }
}
