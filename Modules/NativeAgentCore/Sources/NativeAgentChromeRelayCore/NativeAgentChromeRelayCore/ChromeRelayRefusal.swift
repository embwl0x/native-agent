import Darwin
import Foundation
// Blueprint: | `ChromeRelayRefusal.swift` | Read and match recorded relay refusals to a browser PID and identity |

/// Refusal evidence is current only for the same living browser process, until a newer relay greeting succeeds.
public struct ChromeRelayRefusal: Codable, Sendable {
    public enum Scope: String, Codable, Sendable { case browser, listener }
    public let scope: Scope
    public let check: String
    public let osStatus: Int32?
    public let reason: String
    public let browserPID: pid_t
    public let browserBirthStamp: UInt64?
    public let recordedAt: Date

    public init(scope: Scope, check: String, osStatus: Int32?, reason: String, browserPID: pid_t) {
        self.scope = scope
        self.check = check
        self.osStatus = osStatus
        self.reason = reason
        self.browserPID = browserPID
        self.browserBirthStamp = ChromeHostIdentity.processBirthStamp(browserPID)
        self.recordedAt = Date()
    }

    public static func path(socketPath: String) -> String { socketPath + ".relay-refusal.json" }

    public static func read(socketPath: String) throws -> Self? {
        let path = Self.path(socketPath: socketPath)
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }
        var info = stat()
        guard unsafe fstat(fd, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 == 0o600,
              info.st_size <= 16_384 else {
            throw NSError(domain: "ChromeRelayRefusal", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Chrome relay refusal record is not an owned 0600 regular file of bounded size."])
        }
        return try JSONDecoder().decode(Self.self, from: FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data())
    }

}
