import Foundation

// Blueprint: | `AgentHostACP.swift` | `AgentHostACP`: stdio contracts and version admission |

public struct AgentHostACP: Sendable, Equatable, Codable {
    public let executable: String
    public let arguments: [String]
    public let documentation: String
    public let permissionMode: String
    public let referenceVersion: String
    public var environment: [String: String] = [:]
    public var protocolVersion: Int? = nil
    public var modes: [String]? = nil
    public var supportsLoad: Bool? = nil
    public var supportsResume: Bool? = nil
    public var signIn: String? = nil

    public func startupBlocker(installedVersion: String?) -> String? {
        guard executable == "gemini", arguments.contains("--acp"), arguments.contains("--sandbox"),
              let version = installedVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              version == "0.46.0" || version == "v0.46.0" else { return nil }
        return """
            Gemini CLI 0.46.0 cannot start this sandboxed ACP connection: its launcher consumes the protocol input before starting ACP (upstream issue \
            #23959). Nothing ran and the message was not sent. Use a Gemini release with verified sandboxed ACP support, then reconnect. No fixed version has \
            been verified here; do not disable sandboxing or retry this message automatically.
            """
    }

    public func versionNote(_ reported: String?) -> String {
        guard let reported else { return "Untested version: the program did not report a version. Written against \(referenceVersion) (ACP registry pin)." }
        let tokens = reported.split { !$0.isNumber && $0 != "." && $0 != "-" && !$0.isLetter }
        let matches = tokens.contains { $0 == referenceVersion || $0 == "v" + referenceVersion }
        return matches ? "Written against \(referenceVersion) (ACP registry pin); installed version matches."
            : "Untested version: installed \(reported); written against \(referenceVersion) (ACP registry pin)."
    }
}
