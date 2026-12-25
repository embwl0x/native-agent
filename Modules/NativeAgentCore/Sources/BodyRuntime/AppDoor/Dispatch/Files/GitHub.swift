import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `GitHub.swift` | Resolve a repository or thread, choose the account once, read or send through the door |

struct GitHub: Sendable {
    let repo: String
    let cli: CLI?
    let login: String?
    let session: URLSession?
    let life: TurnDeadline?

    struct Target {
        let repo: String
        var number: Int?
        var commit: String?
        var section: String?

        static var invalid: ToolFailureError {
            ToolFailureError("I need a GitHub owner/repo, owner/repo#number or a GitHub.com link.", effects: .none)
        }

        init(_ value: String, remote: Bool = false) throws {
            var path = value
            var suffix: Int?
            if let prefix = ["git@github.com:", "github.com:"].first(where: { path.hasPrefix($0) }) {
                path.removeFirst(prefix.count)
            } else if path.contains("://") {
                guard let url = URLComponents(string: value), url.host?.lowercased() == "github.com",
                      let scheme = url.scheme, ["https", "http", "ssh", "git"].contains(scheme), url.port == nil, url.password == nil,
                      url.user == nil || url.user == "git", url.path.hasPrefix("/") else { throw Self.invalid }
                path = String(url.path.dropFirst())
            } else if let hash = path.firstIndex(of: "#") {
                suffix = try Self.issue(String(path[path.index(after: hash)...]))
                path = String(path[..<hash])
            }
            if path.hasSuffix("/") { path.removeLast() }
            let parts = path.components(separatedBy: "/")
            guard parts.count == 2 || parts.count == 4 && !remote && suffix == nil else { throw Self.invalid }
            var name = parts[1]
            if parts.count == 2, remote || value.contains(":"), name.hasSuffix(".git") { name.removeLast(4) }
            guard parts[0].wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*/) != nil,
                  name.wholeMatch(of: /[A-Za-z0-9_.-]+/) != nil, name != ".", name != ".." else { throw Self.invalid }
            repo = parts[0] + "/" + name
            number = suffix
            if parts.count == 4 {
                switch parts[2] {
                case "issues", "pull":
                    section = parts[2]
                    number = try Self.issue(parts[3])
                case "commit": commit = parts[3]
                default: throw Self.invalid
                }
            }
        }

        static func issue(_ text: String) throws -> Int {
            guard let n = Int(text), n > 0, String(n) == text else { throw invalid }
            return n
        }

        mutating func select(_ input: [String: JSONValue]) throws {
            if let given = input["number"] {
                guard let n = given.exactIntegerValue, n > 0, number == nil || number == n else { throw Self.invalid }
                number = n
            }
            if let given = input["commit"] {
                guard let sha = given.trimmedString, commit == nil || commit == sha else { throw Self.invalid }
                commit = sha
            }
            if let commit, number != nil || commit.wholeMatch(of: /[0-9a-fA-F]+/) == nil {
                throw ToolFailureError("I need one commit SHA or one issue or pull number.", effects: .none)
            }
            let detail = number != nil || commit != nil
            guard detail ? input["since"] == nil : input["patch"] == nil else {
                throw ToolFailureError("I use since for the repository and patch for a pull request or commit.", effects: .none)
            }
        }
    }

    static func resolve(_ address: String, input: Row, local: Bool, sending: Bool, root: URL, turn: Turn, surface: String) async throws -> Target {
        var target: Target
        if !sending && (!address.contains("/") || address.hasPrefix("/")) {
            guard local else { throw ToolFailureError("I need Full Mac to look up a project. I can read a public owner/repo.", effects: .none) }
            let places = try await Projects.catalog(dataRoot: root, turn: turn, name: address, surface: surface).places
            guard places.count == 1, let remote = places.first?.remote else {
                throw ToolFailureError("I found \(places.count) matching projects. I need one with a remote or its GitHub owner/repo.", effects: .none)
            }
            target = try Target(remote, remote: true)
        } else {
            target = try Target(address)
        }
        try target.select(input)
        return target
    }

    static func watched(_ call: Row, root: URL, turn: Turn, surface: String) async throws -> JSONValue {
        guard var args = call["args"]?.objectValue, let address = ThingArgument.id(args["repo"])?.trimmedNonEmpty else { throw Target.invalid }
        if args["number"] == nil, !address.contains("/"), !address.contains("#") { return .object(call) }
        let target = try await resolve(address, input: args, local: true, sending: false, root: root, turn: turn, surface: surface)
        guard let number = target.number else { return .object(call) }
        var pinned = call
        args["repo"] = .string(target.repo + "#" + String(number))
        args["number"] = nil
        pinned["args"] = .object(args)
        return .object(pinned)
    }

    @concurrent static func perform(_ action: String, input: [String: JSONValue], root: URL, turn: Turn, surface: String) async throws -> JSONValue {
        let sending = action == "github.comment"
        let given = input[sending ? "thread" : "repo"]
        guard let address = ThingArgument.id(given)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty else { throw Target.invalid }
        let access = try await ToolDispatcher(dataRoot: root).fullMacToolAccess(turn: turn, surface: surface)
        let ceiling = turn.fileAccessCeiling
        let local = !turn.untrustedSteering && !ceiling.noPathfulReads && !ceiling.workspace && ceiling.invalidMode == nil && access.fileOpsAllowed
        let target = try await resolve(address, input: input, local: local, sending: sending, root: root, turn: turn, surface: surface)
        let account: (CLI, String)? = if local { try await CLI.signedIn(life: turn.enclosingCall) } else { nil }
        if sending && account == nil {
            throw ToolFailureError("I need Full Mac file access and an active gh account to comment.", effects: .none, status: .refused)
        }
        let github = connection(repo: target.repo, account: account, life: turn.enclosingCall)
        defer { github.session?.finishTasksAndInvalidate() }
        let answer: JSONValue
        if sending {
            guard let number = target.number, let body = input["body"]?.nonblankString else {
                throw ToolFailureError("I need a GitHub issue or pull request and a nonempty comment.", effects: .none)
            }
            answer = try await github.post(number, section: target.section, given: given, body: body)
        } else {
            answer = try await github.read(target, input: input, newest: turn.reach.ranked(nil, usual: 15, most: 100))
        }
        return TurnTraceRedactor.redactValue(answer)
    }

    static func connection(repo: String, account: (CLI, String)?, life: TurnDeadline?) -> GitHub {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = account == nil ? URLSession(configuration: config, delegate: PublicRedirect(), delegateQueue: nil) : nil
        return GitHub(repo: repo, cli: account?.0, login: account?.1, session: session, life: life)
    }

    struct Comment: DoorAnswer {
        let url: String
        let by: String
        let at: String
    }

    private static func same(_ saw: JSONValue, _ now: JSONValue?) -> Bool {
        if saw == now { return true }
        guard let saw = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(saw.stringValue),
              let now = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(now?.stringValue) else { return false }
        return saw == now
    }

    private func post(_ number: Int, section: String?, given: JSONValue?, body: String) async throws -> JSONValue {
        let current = try await thread(number)
        if let section, section != (current.type == "pull" ? "pull" : "issues") {
            throw ToolFailureError("That link and the current thread disagree. I haven't posted.", effects: .none)
        }
        let fields = try current.fields()
        for key in Thread.seen {
            if let saw = given?.objectValue?[key], !Self.same(saw, fields[key]) {
                return .object(["status": .string("refused"), "effects": .string("none"), "current": .object(fields),
                                "error": .string("The thread changed since I read it. I haven't posted.")])
            }
        }
        let result = try await request("issues/\(number)/comments", comment: body).json
        guard let row = result.objectValue, let url = row["html_url"]?.nonblankString,
              let author = row["user"]?.objectValue?["login"]?.nonblankString, let at = row["created_at"]?.nonblankString,
              url.lowercased().hasPrefix(current.id.lowercased() + "#issuecomment-"), row["body"]?.stringValue == body else {
            throw ToolFailureError("I couldn't confirm that comment. Check the thread before sending again.", effects: .unknown)
        }
        return try Comment(url: url, by: author, at: at).answer(status: "completed", ["effects": .string("occurred")])
    }
}
