import Darwin
import Foundation
import NativeAgentChromeRelayCore
import NativeAgentShared
// Blueprint: | `ChromeControlHandshake.swift` | `ChromeControlHandshake`; Authenticated relay identity and bounded hello. |

enum ChromeControlHandshake {
    static let helloSeconds = 5

    static func mintToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<4)
            .map { _ in unsafe String(format: "%016lx", UInt64.random(in: .min ... .max, using: &generator)) }
            .joined()
    }

    static func peerProcessID(descriptor: Int32) -> pid_t? {
        var pid: pid_t = -1
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard unsafe getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0,
              pid > 0 else { return nil }
        return pid
    }

    static func validateConnection(
        descriptor: Int32, expecting: Set<String>, token: String
    ) throws -> pid_t? {
        guard !expecting.isEmpty else {
            throw ChromeControlRuntimeError.handshakeRejected("the app has no authenticated relay identity.")
        }
        guard let pid = peerProcessID(descriptor: descriptor),
              let peer = ChromeHostIdentity.executablePath(ofProcess: pid) else {
            nativeLog("[NativeAgent] Chrome control refused a connection with no readable peer pid.")
            throw ChromeControlRuntimeError.handshakeRejected("the relay's peer process identity could not be read.")
        }
        let resolved = URL(fileURLWithPath: peer).resolvingSymlinksInPath().path
        guard expecting.contains(resolved) else {
            nativeLog("[NativeAgent] Chrome control refused a connection from an unexpected peer executable.")
            throw ChromeControlRuntimeError.handshakeRejected("the peer executable is not the registered relay.")
        }
        do { try ChromeSocketIdentity.checkTrustedPeer(descriptor: descriptor, identifiers: ["NativeAgentChromeRelay"]) }
        catch { throw ChromeControlRuntimeError.handshakeRejected(error.localizedDescription) }
        guard let parent = ChromeHostIdentity.parentProcessID(of: pid) else {
            nativeLog("[NativeAgent] Chrome control refused a relay whose parent could not be read.")
            throw ChromeControlRuntimeError.handshakeRejected("the relay's parent process could not be read.")
        }
        if parent != 1 {
            do { _ = try ChromeHostIdentity.checkedBrowserSigningIdentifier(forProcess: parent) }
            catch { throw ChromeControlRuntimeError.handshakeRejected(error.localizedDescription) }
        }
        let hasParentEvidence = try readHello(descriptor: descriptor, token: token)
        if parent != 1 { return parent }
        guard hasParentEvidence else {
            nativeLog("[NativeAgent] Chrome control refused a reparented relay with no launch-time parent evidence.")
            throw ChromeControlRuntimeError.handshakeRejected("the reparented relay has no valid launch-time browser evidence.")
        }
        return nil
    }

    static func sendHelloAck(descriptor: Int32, generation: UInt64) throws {
        let payload = try ChromeHostIdentity.RelayHandshake.acknowledgment(generation: generation)
        do { try NativeMessagingFramer().writeMessage(payload, toSocket: descriptor, timeout: TimeInterval(helloSeconds)) }
        catch let error as POSIXError {
            throw ChromeControlRuntimeError.handshakeRejected("writing the acknowledgment failed (errno \(error.code.rawValue)): \(error.localizedDescription)")
        }
    }

    private static func readHello(descriptor: Int32, token: String) throws -> Bool {
        let hello: Data
        do {
            guard let frame = try NativeMessagingFramer().readMessage(fromSocket: descriptor, timeout: TimeInterval(helloSeconds)) else {
                throw ChromeControlRuntimeError.handshakeRejected("the relay closed before sending its greeting.")
            }
            hello = frame
        } catch let error as ChromeControlRuntimeError { throw error }
        catch { throw ChromeControlRuntimeError.handshakeRejected("the relay greeting could not be read: \(error.localizedDescription)") }
        do { return try ChromeHostIdentity.RelayHandshake.readGreeting(hello, token: token) }
        catch { throw ChromeControlRuntimeError.handshakeRejected(error.localizedDescription) }
    }
}
