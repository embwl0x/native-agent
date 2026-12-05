import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SenseFailure.swift` | Coded sense failure and readable error projection |

public struct SenseFailure: Codable, Sendable, Hashable, Error {
    public var code: String
    public var message: String
    public var provenance: SenseProvenance?
    public var remedy: JSONValue?

    public var status: String { code == "cancelled" ? "cancelled" : ["timeout", "fetch_timeout"].contains(code) ? "timeout" : "failed" }

    public func failureEvidence(render: (String) -> String = { $0 }) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["status": .string(status), "failure_code": .string(code),
            "reason": .string(code), "detail": .string(render(message))]
        fields["remedy"] = remedy
        if let provenance {
            var value: [String: JSONValue] = ["senseID": .string(provenance.senseID), "version": .int(Int64(provenance.version)),
                "uses": .int(Int64(provenance.uses)), "corrections": .int(Int64(provenance.corrections))]
            if provenance.origin != .builtIn, let grownAt = provenance.grownAt {
                value["grownAt"] = .double(grownAt.timeIntervalSinceReferenceDate)
            }
            value["origin"] = .string(provenance.origin.rawValue)
            fields["provenance"] = .object(value)
        }
        return fields
    }

    public init(code: String, message: String, provenance: SenseProvenance? = nil, remedy: JSONValue? = nil) {
        self.code = code; self.message = message
        self.provenance = provenance
        self.remedy = remedy
    }

    public init(_ error: Error, code: String = "failed") {
        if let failure = error as? SenseFailure { self = failure; return }
        let failure = error as? ToolFailureError
        self.init(code: code, message: error.localizedDescription)
        guard let failure else { return }
        remedy = failure.remedy()
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(code); hasher.combine(message)
        hasher.combine(provenance)
    }
}

extension SenseFailure: LocalizedError {
    public var errorDescription: String? { message.isEmpty ? code : message }
}
