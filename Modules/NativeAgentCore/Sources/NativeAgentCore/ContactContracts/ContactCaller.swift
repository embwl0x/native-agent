import Foundation
import NativeAgentShared
import CryptoKit
import Darwin
// Blueprint: | `ContactCaller.swift` | `ContactCaller`: who calls through a contact's door, its own conversation id, its name and whether it still runs |

public struct ContactCaller: Sendable, Hashable {
    public static let sessionHeader = "x-nativeagent-session"

    public static func sessionHint(_ params: [String: Any]) -> String? {
        let client = params["clientInfo"] as? [String: Any]
        let fields: [[String: Any]?] = [params, params["_meta"] as? [String: Any], client, client?["_meta"] as? [String: Any]]
        var hints: [String] = []
        for case let field? in fields {
            for key in field.keys.sorted() {
                let leaf = key.split(separator: "/").last.map(String.init) ?? key
                let kind = leaf.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
                    .replacingOccurrences(of: "uuid", with: "id")
                guard ["sessionid", "conversationid", "threadid", "chatsessionid", "claudesessionid"].contains(kind),
                      let text = field[key] as? String, !text.isEmpty, text.utf8.count <= 512,
                      text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { continue }
                hints.append("\(kind):\(text.utf8.count):\(text)")
            }
        }
        guard !hints.isEmpty else { return nil }
        return SHA256Hex.of(utf8: Set(hints).sorted().joined(separator: "\n"))
    }

    public static func scoped(_ base: String, hint: String?, name: String?) -> String {
        guard hint != nil || name != nil else { return base }
        let key = base + "\n" + (hint ?? "") + "\n" + (name?.lowercased() ?? "")
        return base + "-" + SHA256Hex.of(utf8: key, prefixBytes: 12)
    }

    public static let header = "x-nativeagent-caller"
    public let pid: Int32
    public let seconds: Int64
    public let microseconds: Int32

    public struct Unreadable: Error, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    init?(pid: Int32, seconds: Int64, microseconds: Int32) {
        guard pid > 0, (0..<(Int64(1) << 40)).contains(seconds), (0..<1_000_000).contains(microseconds) else { return nil }
        self.pid = pid; self.seconds = seconds; self.microseconds = microseconds
    }

    public init(header value: String) throws {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard value.utf8.count <= 40, parts.count == 3,
              parts.allSatisfy({ part in (1...13).contains(part.utf8.count) && part.utf8.allSatisfy { (0x30...0x39).contains($0) } }),
              let pid = Int32(parts[0]), let seconds = Int64(parts[1]), let microseconds = Int32(parts[2]),
              let caller = ContactCaller(pid: pid, seconds: seconds, microseconds: microseconds) else {
            throw Unreadable(message: "The \(Self.header) header must be <pid>.<start seconds>.<start microseconds>, in decimal digits.")
        }
        self = caller
    }

    public var headerValue: String { "\(pid).\(seconds).\(microseconds)" }

    public static func parent() throws -> ContactCaller {
        let pid = getppid()
        guard let caller = try running(pid) else {
            throw Unreadable(message: "The connector's host process \(pid) has no readable start time, so it cannot name its caller.")
        }
        return caller
    }

    public func isLive() throws -> Bool {
        try Self.running(pid) == self
    }

    public func relayIsLive(command: String = "nativeagent-link") throws -> Bool {
        guard try isLive() else { return false }
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard unsafe sysctl(&name, u_int(name.count), nil, &size, nil, 0) == 0 else {
            throw Unreadable(message: "The process table's size could not be read (errno \(errno)).")
        }
        let stride = unsafe MemoryLayout<kinfo_proc>.stride
        size += size / 8 + 32 * stride
        var table = unsafe [kinfo_proc](repeating: kinfo_proc(), count: size / stride)
        guard unsafe sysctl(&name, u_int(name.count), &table, &size, nil, 0) == 0 else {
            throw Unreadable(message: "The process table could not be read (errno \(errno)).")
        }
        return unsafe table.prefix(size / stride).contains { info in
            unsafe info.kp_eproc.e_ppid == pid && withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
                unsafe String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) == command
            }
        }
    }

    public static func running(_ pid: Int32) throws -> ContactCaller? {
        var info = unsafe kinfo_proc()
        var size = unsafe MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard unsafe sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0 else {
            let failure = errno
            if failure == ESRCH { return nil }
            throw Unreadable(message: "The process table entry of process \(pid) could not be read (errno \(failure)).")
        }
        guard size != 0, unsafe Int32(info.kp_proc.p_stat) != SZOMB, unsafe info.kp_proc.p_flag & P_WEXIT == 0 else { return nil }
        let start = unsafe info.kp_proc.p_un.__p_starttime
        return ContactCaller(pid: pid, seconds: Int64(start.tv_sec), microseconds: start.tv_usec)
    }

    public static func shared(peer: String) -> String { "mcp-" + peer }

    public func conversation(peer: String) -> String {
        let body = Self.body(pid: pid, seconds: seconds, microseconds: microseconds)
        let hex = SHA256Hex.encode(body + Self.check(body, peer: peer))
        let groups = [(0, 8), (8, 4), (12, 4), (16, 4), (20, 12)].map { String(hex.dropFirst($0.0).prefix($0.1)) }
        return "mcp-" + groups.joined(separator: "-")
    }

    public init?(conversation: String, peer: String) {
        guard BridgeCore.validMCPSession(conversation), conversation != Self.shared(peer: peer),
              let uuid = UUID(uuidString: String(conversation.dropFirst(4).prefix(36))) else { return nil }
        let bytes = withUnsafeBytes(of: uuid.uuid) { unsafe Array($0) }
        let body = Array(bytes[0..<12])
        guard Array(bytes[12..<16]) == Self.check(body, peer: peer) else { return nil }
        func number(_ range: Range<Int>) -> Int64 { body[range].reduce(Int64(0)) { $0 << 8 | Int64($1) } }
        guard let pid = Int32(exactly: number(0..<4)), let microseconds = Int32(exactly: number(9..<12)),
              let caller = ContactCaller(pid: pid, seconds: number(4..<9), microseconds: microseconds) else { return nil }
        self = caller
    }

    public static func held(_ conversation: String?, peer: String) -> String? {
        guard let conversation else { return nil }
        guard BridgeCore.validMCPSession(conversation) else { return nil }
        return conversation.lowercased()
    }

    public func name(contact: String) -> String {
        let opened = Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(microseconds) / 1_000_000)
        return contact + ", " + opened.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private static func body(pid: Int32, seconds: Int64, microseconds: Int32) -> [UInt8] {
        func bytes(_ value: Int64, _ count: Int) -> [UInt8] { (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        return bytes(Int64(pid), 4) + bytes(seconds, 5) + bytes(Int64(microseconds), 3)
    }

    private static func check(_ body: [UInt8], peer: String) -> [UInt8] {
        Array(SHA256.hash(data: Data("nativeagent-caller\n".utf8) + Data(peer.utf8) + Data([0]) + Data(body)).prefix(4))
    }
}
