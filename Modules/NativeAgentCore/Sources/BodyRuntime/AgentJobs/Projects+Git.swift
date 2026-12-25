import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `Projects+Git.swift` | Confined local Git reads and a separate read of advertised branch tips outside the checkout, without a fetch |

extension Projects {
    struct Git: Sendable {
        private actor LocalReads {
            private var available = ProcessInfo.processInfo.activeProcessorCount
            private var waiting = [CheckedContinuation<Void, Never>]()

            func run(_ command: [String], folder: URL, environment: [String: String], input: String?) async throws -> ProcessRunResult {
                if available > 0 { available -= 1 }
                else { await withCheckedContinuation { waiting.append($0) } }
                defer {
                    if waiting.isEmpty { available += 1 }
                    else { waiting.removeFirst().resume() }
                }
                try Task.checkCancellation()
                try VerifiedPath.confirmNoSymlink(folder)
                return try await ProcessExecution().run(executable: "/usr/bin/sandbox-exec", arguments: command, currentDirectory: folder,
                    environment: environment, standardInput: input.map { Data($0.utf8) }, timeoutSeconds: nil, outputByteLimit: .max)
            }
        }

        private static let reads = LocalReads()
        let profile: String
        let executable: Result<String, ToolFailureError>

        init(dataRoot: URL, turn: Turn) {
            let context = ConnectorActionContext(repoRoot: nil, fileAccess: ["mode": .string("full")], dataRoot: dataRoot, turn: turn)
            let denied = MacControlSensitivePathFence.credentialRoots(dataRoot: dataRoot)
                + MacControlSensitivePathFence.bannedHomePrefixes.map { InstallPaths.current.home.appendingPathComponent($0) }
            profile = FileSystemActions.gitReadOnlySandboxProfile(context, denyingReadRoots: denied)
            executable = FileSystemActions.gitExecutablePath()
        }

        func local(_ path: String, _ arguments: [String], input: String? = nil, empty: Int32? = nil) async throws -> String {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            var environment = FileSystemActions.gitReadOnlyEnvironment
            environment["GIT_NO_LAZY_FETCH"] = "1"
            environment["GIT_NO_REPLACE_OBJECTS"] = "1"
            environment["LC_ALL"] = "C"
            let command = ["-p", profile, try executable.get()] + FileSystemActions.gitReadOnlyConfigOverrideArgs + arguments
            let run = try await Self.reads.run(command, folder: folder, environment: environment, input: input)
            guard run.stderr.isEmpty, !run.stdoutTruncated, !run.stderrTruncated,
                  run.exitCode == 0 || (run.exitCode == empty && run.stdout.isEmpty) else { throw CocoaError(.fileReadUnknown) }
            return run.stdout
        }

        func locate(_ place: inout Place) async throws {
            let output = try await local(place.path, ["config", "--local", "--includes", "--null", "--get-regexp", #"^remote\..*\.(push)?url$"#], empty: 1)
            for entry in output.split(separator: "\0") {
                let pair = entry.split(separator: "\n", maxSplits: 1)
                guard pair.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
                let push = pair[0].hasSuffix(".pushurl")
                let name = String(pair[0].dropFirst(7).dropLast(push ? 8 : 4))
                guard !name.isEmpty, ChatSecretRedactor.redactText(name) == name, let address = Self.address(String(pair[1])) else {
                    place.unavailable = "A remote address is private or unsupported."
                    continue
                }
                if place.remotes[name] == address { continue }
                var label = push ? name + " (push)" : name
                while let existing = place.remotes[label], existing != address { label += "+" }
                place.remotes[label] = address
            }
        }

        static func address(_ raw: String) -> String? {
            guard !raw.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\0" }) else { return nil }
            let address: String
            if raw.hasPrefix("/") { address = URL(fileURLWithPath: raw).standardizedFileURL.path }
            else if let file = URL(string: raw), file.isFileURL, file.host?.isEmpty != false { address = file.standardizedFileURL.path }
            else if var url = URLComponents(string: raw), let scheme = url.scheme, ["https", "http", "ssh", "git"].contains(scheme),
               let host = url.host, !host.isEmpty, !host.hasPrefix("-") {
                url.password = nil
                if scheme != "ssh" || url.user != "git" { url.user = nil }
                url.query = nil
                url.fragment = nil
                guard let clean = url.string else { return nil }
                address = clean
            } else if raw.wholeMatch(of: /(?:git@)?[a-zA-Z0-9][a-zA-Z0-9.\-]*:[a-zA-Z0-9_.\-\/]+/) != nil {
                address = raw
            } else { return nil }
            guard ChatSecretRedactor.redactText(address) == address else { return nil }
            return address
        }

        struct Heads: Sendable {
            var branches = [String: String]()
            var primary: String?
        }

        func advertised(_ address: String, branch: String? = nil) async throws -> Heads {
            let selected = branch.map { "refs/heads/" + $0 }
            if address.hasPrefix("/") {
                let inner = address + "/.git"
                let own = FileManager.default.fileExists(atPath: inner) ? inner : address
                let output = try await local(address, ["--git-dir=" + own, "for-each-ref", "--format=%(HEAD)%09%(objectname)%09%(refname)", selected ?? "refs/heads"])
                return try Self.heads(output, local: true)
            }
            var environment = FileSystemActions.gitReadOnlyEnvironment
            environment["GIT_CONFIG_NOSYSTEM"] = nil
            environment["SSH_AUTH_SOCK"] = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
            environment["GIT_ALLOW_PROTOCOL"] = "https:ssh:git:http"
            environment["GIT_SSH_COMMAND"] = "/usr/bin/ssh -oBatchMode=yes -oStrictHostKeyChecking=yes -oUpdateHostKeys=no -oControlMaster=no"
            environment["GIT_ASKPASS"] = "/usr/bin/false"
            environment["GCM_INTERACTIVE"] = "never"
            let remoteProfile = """
                (version 1) (allow default) (deny file-write*) (allow file-write* (literal "/dev/null"))
                (deny appleevent-send) (deny signal)
                """
            let args = ["-p", remoteProfile, try executable.get(), "--no-pager", "-c", "http.followRedirects=false",
                        "ls-remote", "--symref", "--", address, "HEAD", selected ?? "refs/heads/*"]
            let run = try await ProcessExecution().run(executable: "/usr/bin/sandbox-exec", arguments: args,
                currentDirectory: URL(fileURLWithPath: "/"), environment: environment, standardInput: nil, timeoutSeconds: nil, outputByteLimit: .max)
            guard run.exitCode == 0, !run.stdoutTruncated, !run.stderrTruncated else { throw CocoaError(.fileReadUnknown) }
            return try Self.heads(run.stdout)
        }

        private static func heads(_ output: String, local: Bool = false) throws -> Heads {
            var heads = Heads()
            for row in output.split(separator: "\n") {
                let fields = row.split(separator: "\t")
                guard fields.count == (local ? 3 : 2), let ref = fields.last else { throw CocoaError(.fileReadCorruptFile) }
                if !local, ref == "HEAD" {
                    let prefix = "ref: refs/heads/"
                    if fields[0].hasPrefix(prefix) { heads.primary = String(fields[0].dropFirst(prefix.count)) }
                    continue
                }
                guard ref.hasPrefix("refs/heads/") else { continue }
                let sha = fields[local ? 1 : 0], branch = String(ref.dropFirst(11))
                guard validID(sha), !branch.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                heads.branches[branch] = String(sha)
                if local, fields[0] == "*" { heads.primary = branch }
            }
            return heads
        }

        func commit(_ id: String, in path: String) async throws -> String {
            if Self.validID(id) { return id }
            let full = try? await local(path, ["rev-parse", "--verify", "--quiet", "--end-of-options", id + "^{commit}"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard let full, Self.validID(full), full.hasPrefix(id.lowercased()) else { throw JobRefusal("I can’t find one commit starting with \(id) in this project.") }
            return full
        }

        static func validID(_ value: some StringProtocol) -> Bool {
            (value.count == 40 || value.count == 64) && looksLikeID(value)
        }

        static func looksLikeID(_ value: some StringProtocol) -> Bool {
            (4...64).contains(value.count) && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
        }
    }
}
