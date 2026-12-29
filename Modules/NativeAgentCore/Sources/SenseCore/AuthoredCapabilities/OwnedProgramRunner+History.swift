import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `OwnedProgramRunner+History.swift` | The exact answers delivered to an ability, bounded at the helper boundary, and closed journal replay for an edit |

extension OwnedProgramRunner {
    package final class Capture: Sendable {
        static let limit = 512 * 1024
        private let saved = Mutex<Data?>(nil)
        private let isWake: Bool
        package init(isWake: Bool) { self.isWake = isWake }
        package var data: Data? { saved.withLock { $0 } }

        func finish(input: JSONValue?, returned: JSONValue, calls: [JSONValue], version: String) {
            guard let input else { return }
            let run = JSONValue.object(["input": input, "returned": returned, "calls": .array(calls),
                                        "version": .string(version), "is_wake": .bool(isWake)])
            guard let bytes = try? run.serializedData(pretty: false), bytes.count <= Self.limit,
                  !NativeAgentSecretRedactor.containsAuditSecret(String(decoding: bytes, as: UTF8.self)),
                  NativeAgentSecretRedactor.secretPath(input) == nil, NativeAgentSecretRedactor.secretPath(returned) == nil else { return }
            saved.withLock { $0 = bytes }
        }
    }
}

extension OwnedProgramRunner.Journal {
    func remember(_ kind: String, _ id: String, args: Data, arguments: JSONValue?, out: String) {
        guard execution.capture != nil, recordingBytes <= OwnedProgramRunner.Capture.limit else { return }
        recordingBytes += args.count + out.utf8.count + id.utf8.count + kind.utf8.count + 64
        guard recordingBytes <= OwnedProgramRunner.Capture.limit,
              let arguments, let answer = try? JSONValue.parse(Data(out.utf8)),
              NativeAgentSecretRedactor.secretPath(arguments) == nil, NativeAgentSecretRedactor.secretPath(answer) == nil else {
            recordingBytes = OwnedProgramRunner.Capture.limit + 1
            recording.removeAll()
            return
        }
        let signature = Self.signature(kind, id, args)
        let write = kind != "bindings" && recordingWrite
        recording.append(.object(["call": signature, "out": .string(out), "write": .bool(write)]))
    }

    static func signature(_ kind: String, _ id: String, _ args: Data) -> JSONValue {
        .array([.string(kind), .string(id), .string(String(decoding: args, as: UTF8.self)), .int(0)])
    }

    func answerFromHistory(_ kind: String, _ id: String, args: Data) throws -> String {
        let signature = Self.signature(kind, id, args)
        let arguments = try JSONValue.parse(args)
        var instead: JSONValue?
        while replayed < replay.count {
            let entry = replay[replayed].objectValue
            if sameCall(entry?["call"], signature, arguments: arguments), let answer = entry?["out"]?.stringValue {
                replayed += 1
                return answer
            }
            if let earlier = entry?["call"], let parts = earlier.arrayValue, parts.count == 4 {
                if instead == nil, parts[0] == .string(kind), parts[1] == .string(id) { instead = earlier }
                if entry?["write"] == .bool(true) { omittedWrites.append(earlier) }
            }
            replayed += 1
        }
        stopped = ["reason": .string("unasked"), "asked": signature, "instead_of": instead ?? .null]
        throw SenseFailure(code: "unasked", message: "There is no recorded answer for this call.")
    }

    func comparisonReceipt() -> JSONValue {
        var result: [String: JSONValue] = ["returned": returned, "status": .string(stopped == nil && error == nil ? "ok" : "failed")]
        if let stopped { result["stopped"] = .object(stopped) }
        if let error { result["error"] = .object(error) }
        result["omitted"] = .array(omittedWrites + replay.dropFirst(replayed).compactMap { row in
            row.objectValue?["write"] == .bool(true) ? row.objectValue?["call"] : nil
        })
        return .object(result)
    }
}
