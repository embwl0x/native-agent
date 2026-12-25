import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `GitHub+API.swift` | One call's GitHub.com route, the active gh account or public GETs, and the lifetime of each request |

extension GitHub {
    struct CLI: Sendable {
        let executable: String
        let environment: [String: String]
        let life: TurnDeadline?

        func run(_ arguments: [String], input: Data? = nil) async throws -> String {
            let result: ProcessRunResult
            do {
                result = try await ProcessExecution().run(executable: executable, arguments: arguments,
                    currentDirectory: URL(fileURLWithPath: "/"), environment: environment, standardInput: input,
                    timeoutSeconds: nil, outputByteLimit: .max, life: life)
            } catch let stopped as ProcessRunCancellation {
                guard input != nil else { throw CancellationError() }
                result = stopped.result
            } catch let failure as ProcessRunIOFailure {
                throw ToolFailureError(failure.localizedDescription, effects: input == nil ? .none : .unknown)
            }
            guard result.exitCode == 0 else {
                let reason = TurnTraceRedactor.redactText(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
                let advice = input == nil ? "" : " I couldn't confirm the post. Check the thread before repeating."
                throw ToolFailureError("gh exited \(result.exitCode). \(reason)\(advice)", effects: input == nil ? .none : .unknown)
            }
            guard !result.stdoutTruncated else {
                throw ToolFailureError("I couldn't read the gh response.", effects: input == nil ? .none : .unknown)
            }
            return result.stdout
        }

        static func signedIn(life: TurnDeadline?) async throws -> (CLI, String)? {
            var environment = try AgentHostCommandLines.loginEnvironment.get()
            guard let path = AgentHostCommandLines.resolveCommand("gh", environment: environment) else { return nil }
            environment["GH_PROMPT_DISABLED"] = "1"
            environment["GH_NO_UPDATE_NOTIFIER"] = "1"
            environment["GH_NO_EXTENSION_UPDATE_NOTIFIER"] = "1"
            let cli = CLI(executable: path, environment: environment, life: life)
            let output = try await cli.run(["auth", "status", "--active", "--hostname", "github.com", "--json", "hosts",
                                            "--jq", #"[.hosts["github.com"][]? | {state,login}]"#])
            let status = try JSONValue.parse(Data(output.utf8))
            if status == .array([]) { return nil }
            guard let hosts = status.arrayValue, hosts.count == 1, let entry = hosts.first?.objectValue,
                  entry["state"] == .string("success"), let login = entry["login"]?.nonblankString else {
                throw ToolFailureError("I couldn't verify the active github.com account in gh.", effects: .none)
            }
            return (cli, login)
        }
    }

    final class PublicRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let url = request.url
            completionHandler(url?.scheme == "https" && url?.host == "api.github.com" && url?.port == nil
                              && url?.user == nil && url?.password == nil ? request : nil)
        }
    }

    struct Page: Sendable {
        let json: JSONValue
        let more: Bool

        init(_ json: JSONValue, link: String?) {
            self.json = json
            more = link?.contains(#"rel="next""#) == true
        }
    }

    func request(_ path: String, comment: String? = nil) async throws -> Page {
        try Task.checkCancellation()
        let endpoint = "repos/\(repo)" + (path.isEmpty ? "" : "/" + path)
        if let cli {
            var args = ["api", "--hostname", "github.com", endpoint]
            if let comment {
                args += ["--method", "POST", "--input", "-"]
                let sent = try await cli.run(args, input: JSONEncoder().encode(["body": comment]))
                guard let answer = try? JSONValue.parse(Data(sent.utf8)) else {
                    throw ToolFailureError("I couldn't read the reply to the comment. Check the thread before sending again.", effects: .unknown)
                }
                return Page(answer, link: nil)
            }
            args.append("--include")
            let output = try await cli.run(args).replacingOccurrences(of: "\r\n", with: "\n")
            guard let end = output.range(of: "\n\n") else { throw Self.malformed }
            let link = output[..<end.lowerBound].split(separator: "\n").first { $0.lowercased().hasPrefix("link:") }
            return try Page(JSONValue.parse(Data(output[end.upperBound...].utf8)), link: link.map(String.init))
        }
        guard comment == nil, let session, let url = URL(string: "https://api.github.com/" + endpoint) else {
            throw ToolFailureError("I need the active gh account to send a comment.", effects: .none)
        }
        var request = URLRequest(url: url)
        request.setValue("NativeAgent", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request, life: life)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else {
            let error = (try? JSONValue.parse(data))?.objectValue?["message"]?.stringValue
            let message = TurnTraceRedactor.redactText(error ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
            throw ToolFailureError("GitHub HTTP \(http.statusCode). \(message)", effects: .none)
        }
        return try Page(JSONValue.parse(data), link: http.value(forHTTPHeaderField: "Link"))
    }
}
