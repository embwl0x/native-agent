import CoreFoundation
import Darwin
import Foundation
import PersistenceCore
import Security
// Blueprint: | `ChromeHostIdentity.swift` | Read browser and relay identity and allowed origins |

public enum ChromeHostIdentity {
    public enum RelayHandshake {
        private static let version: Int64 = 1

        private enum Frame: String { case hello, acknowledgment = "hello_ack" }

        public struct Rejection: LocalizedError {
            let reason: String
            public var errorDescription: String? { reason }
        }

        public static func greeting(token: String, parent: ParentEvidence) throws -> Data {
            var fields: [String: Any] = ["version": version, "type": Frame.hello.rawValue, "token": token]
            fields.merge(parent.helloFields) { _, value in value }
            return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        }

        public static func readGreeting(_ data: Data, token: String) throws -> Bool {
            guard let value = try? JSONValue.parse(data), case .object(let fields) = value else {
                throw Rejection(reason: "the relay greeting is not a JSON object.")
            }
            guard fields["version"] == .int(version), fields["type"] == .string(Frame.hello.rawValue) else {
                throw Rejection(reason: "the relay greeting has an unsupported protocol version or type.")
            }
            guard !token.isEmpty, fields["token"] == .string(token) else {
                throw Rejection(reason: "the relay greeting does not carry this listener's credential.")
            }
            return ParentEvidence.isWellFormed(
                bundleIdentifier: fields[ParentEvidence.bundleIDField]?.stringValue,
                processID: fields[ParentEvidence.processIDField]?.strictInt,
                validatedAt: fields[ParentEvidence.validatedAtField]?.doubleValue
            )
        }

        public static func acknowledgment(generation: UInt64) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "version": version, "type": Frame.acknowledgment.rawValue, "generation": String(generation),
            ], options: [.sortedKeys])
        }

        public static func readAcknowledgment(_ data: Data) throws -> String {
            let value: Any
            do { value = try JSONSerialization.jsonObject(with: data) }
            catch { throw Rejection(reason: "the app acknowledgement is not valid JSON: \(error.localizedDescription)") }
            guard let fields = value as? [String: Any] else {
                throw Rejection(reason: "the app acknowledgement is not a JSON object.")
            }
            guard fields["version"] as? Int == Int(version),
                  fields["type"] as? String == Frame.acknowledgment.rawValue,
                  let generation = fields["generation"] as? String, !generation.isEmpty else {
                throw Rejection(reason: "the app acknowledgement has an invalid version, type or listener generation.")
            }
            return generation
        }
    }

    public static func tokenPath(forSocketPath socketPath: String) -> String {
        URL(fileURLWithPath: socketPath)
            .deletingLastPathComponent()
            .appendingPathComponent("chrome-control.token")
            .path
    }

    public struct FileIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t

        public init?(path: String) {
            var info = stat()
            guard unsafe lstat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    public static let extensionID = "egdbijiogeeggnmjheomgnnkhmlepfcn"

    public static var allowedOrigin: String { "chrome-extension://\(extensionID)/" }

    private static let browserSigningTeams: [String: String] = [
        "com.google.Chrome": "EQHXZ8M8AV",
        "com.google.Chrome.beta": "EQHXZ8M8AV",
        "com.google.Chrome.dev": "EQHXZ8M8AV",
        "com.google.Chrome.canary": "EQHXZ8M8AV",
        "com.microsoft.edgemac": "UBF8T346G9",
        "com.microsoft.edgemac.Beta": "UBF8T346G9",
        "com.microsoft.edgemac.Dev": "UBF8T346G9",
        "com.microsoft.edgemac.Canary": "UBF8T346G9",
        "com.brave.Browser": "KL8N8XSYF4",
        "com.brave.Browser.beta": "KL8N8XSYF4",
        "com.brave.Browser.nightly": "KL8N8XSYF4",
        "com.vivaldi.Vivaldi": "4XF3XNRN6Y",
        "com.operasoftware.Opera": "A2P9LX4JPN",
        "company.thebrowser.Browser": "HQ6RZL8FMF",
    ]

    public static var browserSigningIdentifiers: [String] { browserSigningTeams.keys.sorted() }

    public static func executablePath(ofProcess pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = unsafe proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    public static func parentProcessID(of pid: pid_t) -> pid_t? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
        let read = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, pointer, expected)
        }
        guard read == expected, info.pbi_ppid > 0 else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private static var validationFlags: SecCSFlags { [] }

    public struct SigningFailure: Error, LocalizedError, Sendable {
        public let check: String
        public let status: OSStatus
        public var errorDescription: String? {
            "\(check) failed (OSStatus \(status)): \(SecCopyErrorMessageString(status, nil) as String? ?? "unknown Security error")."
        }
    }

    public static func checkedBrowserSigningIdentifier(forProcess pid: pid_t) throws -> String {
        func requireSuccess(_ status: OSStatus, _ check: String) throws {
            guard status == errSecSuccess else { throw SigningFailure(check: check, status: status) }
        }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        try requireSuccess(unsafe SecCodeCopyGuestWithAttributes(nil, attributes, [], &code), "SecCodeCopyGuestWithAttributes")
        guard let code else { throw SigningFailure(check: "running code identity", status: errSecCSNoSuchCode) }
        try requireSuccess(SecCodeCheckValidity(code, validationFlags, nil), "SecCodeCheckValidity (running browser)")
        var staticCode: SecStaticCode?
        try requireSuccess(unsafe SecCodeCopyStaticCode(code, [], &staticCode), "SecCodeCopyStaticCode (running browser)")
        guard let staticCode else { throw SigningFailure(check: "running browser signing information", status: errSecCSNoSuchCode) }
        var information: CFDictionary?
        try requireSuccess(unsafe SecCodeCopySigningInformation(staticCode, [], &information), "SecCodeCopySigningInformation")
        guard let identifier = (information as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String,
              let team = browserSigningTeams[identifier] else {
            throw SigningFailure(check: "browser signing identifier admission", status: errSecCSReqFailed)
        }
        let text = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        var requirement: SecRequirement?
        try requireSuccess(SecRequirementCreateWithString(text as CFString, [], &requirement), "SecRequirementCreateWithString (browser vendor)")
        try requireSuccess(SecCodeCheckValidity(code, validationFlags, requirement), "SecCodeCheckValidity (browser vendor \(identifier))")
        return identifier
    }

    public static func processBirthStamp(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
        let read = withUnsafeMutablePointer(to: &info) { unsafe proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, expected) }
        guard read == expected else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    public static func argumentsCarryAllowedOrigin(_ arguments: [String]) -> Bool {
        let origin = allowedOrigin
        let withoutSlash = String(origin.dropLast())
        return arguments.dropFirst().contains { $0 == origin || $0 == withoutSlash }
    }

    public struct ParentEvidence: Sendable {
        public static let bundleIDField = "parent_bundle_id"
        public static let processIDField = "parent_pid"
        public static let validatedAtField = "parent_validated_at"
        public static let maximumAgeSeconds: TimeInterval = 300
        public static let clockSkewSeconds: TimeInterval = 60

        public let bundleIdentifier: String
        public let processID: pid_t
        public let validatedAt: Date

        public init(bundleIdentifier: String, processID: pid_t, validatedAt: Date) {
            self.bundleIdentifier = bundleIdentifier
            self.processID = processID
            self.validatedAt = validatedAt
        }

        public var helloFields: [String: Any] {
            [
                Self.bundleIDField: bundleIdentifier,
                Self.processIDField: Int(processID),
                Self.validatedAtField: validatedAt.timeIntervalSince1970,
            ]
        }

        public static func isWellFormed(
            bundleIdentifier: String?,
            processID: Int?,
            validatedAt: Double?,
            now: Date = Date()
        ) -> Bool {
            guard let bundleIdentifier,
                  ChromeHostIdentity.browserSigningIdentifiers.contains(bundleIdentifier),
                  let processID, processID > 0,
                  let validatedAt else { return false }
            let age = now.timeIntervalSince1970 - validatedAt
            return age >= -clockSkewSeconds && age <= maximumAgeSeconds
        }
    }

    public static func isBundledRelay(executablePath path: String) -> Bool {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard url.lastPathComponent == "NativeAgentChromeRelay" else { return false }
        let macOSDirectory = url.deletingLastPathComponent()
        guard macOSDirectory.lastPathComponent == "MacOS" else { return false }
        let contents = macOSDirectory.deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents" else { return false }
        return contents.deletingLastPathComponent().pathExtension == "app"
    }
}
