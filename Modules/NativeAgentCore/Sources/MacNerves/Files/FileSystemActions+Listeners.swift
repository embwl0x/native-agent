import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `FileSystemActions+Listeners.swift` | `FileSystemActions.localListeners`: which process owns each listening local TCP port, read with lsof and no network request |

extension FileSystemActions {
    static func localListeners(port: Int?) -> JSONValue {
        let run = runProcess("/usr/sbin/lsof", ["-nP", "+c", "0", "-F", "pcn", port.map { "-iTCP:\($0)" } ?? "-iTCP", "-sTCP:LISTEN"],
            timeout: 10, captureByteLimit: 512 * 1024)
        let unavailable = errResult(run.timedOut ? "lsof did not finish within 10 seconds; no listener is known."
            : "This Mac's listening sockets could not be inspected; no listener is known.", code: "listeners_unavailable")
        guard run.launched, !run.timedOut, !run.captureReadFailed, !run.stdoutTruncated,
              case .exited(let code)? = run.termination, code == 0 || code == 1 else { return unavailable }
        let diagnostic = run.stderrTruncated || !run.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if code == 1 && run.stdout.isEmpty && diagnostic { return unavailable }
        var rows: [(port: Int, address: String, pid: Int64, process: String)] = []
        var pid: Int64?
        var process = ""
        var unparsed = 0
        for line in run.stdout.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p":
                pid = Int64(value); process = ""
                if pid == nil { unparsed += 1 }
            case "c": process = value
            case "n":
                guard let pid, let colon = value.lastIndex(of: ":"), let number = Int(value[value.index(after: colon)...]),
                      (0...65_535).contains(number) else {
                    unparsed += 1
                    continue
                }
                let address = String(value[..<colon])
                if !rows.contains(where: { $0.pid == pid && $0.port == number && $0.address == address }) {
                    rows.append((number, address, pid, process))
                }
            default: continue
            }
        }
        rows.sort { ($0.port, $0.pid, $0.address) < ($1.port, $1.pid, $1.address) }
        let incomplete = diagnostic || unparsed > 0
        var result: [String: JSONValue] = [
            "ok": .bool(true), "status": .string(incomplete ? "partial" : "ok"), "complete": .bool(!incomplete), "source": .string("lsof -nP -iTCP -sTCP:LISTEN"),
            "listeners": .array(rows.map { .object(["port": .int(Int64($0.port)), "address": .string($0.address),
                "pid": .int($0.pid), "process": .string($0.process), "protocol": .string("tcp")]) }),
            "note": .string("""
                Listening TCP sockets of the processes this user can inspect, read on this Mac without name lookups or any network \
                request. A process run by another user or by root may be missing; UDP is not read.
                """),
        ]
        if diagnostic {
            result["incomplete"] = .string("lsof reported that part of this Mac could not be inspected; a listener may be missing.")
        }
        if unparsed > 0 { result["unparsed_records"] = .int(Int64(unparsed)) }
        if let port {
            result["port"] = .int(Int64(port))
            if rows.isEmpty && !incomplete { result["answer"] = .string("No process this user can inspect is listening on TCP port \(port).") }
        }
        return .object(result)
    }
}
