import CryptoKit
import Foundation
import PersistenceCore
// Blueprint: | `OwnedProgram.swift` | Sealed authored program identity, owner and material |

/// Executable bytes grant no admission; the lifecycle owner checks selected version and authority before execution.
public struct OwnedProgram: Codable, Sendable, Equatable {
    /// Version digests seal their kind, so every part must retain its sealed kind.
    public enum Kind: String, Codable, Sendable { case sense, part = "ability", script, turn, tool, skill }
    public enum Entry: String, Codable, Sendable {
        case functionBody, run, verbs, face, sense
        public var callable: Bool { self == .run || self == .verbs }
    }

    public let kind: Kind
    public let id: String
    /// Execution identity is caller-supplied; candidate identity seals all inputs.
    public let version: String
    public let source: String
    /// Hash only source bytes so this digest remains distinct from candidate identity.
    public let digest: String
    public let entry: Entry
    public let schema: JSONValue
    public let dependencies: [String]
    public let permissions: [String]
    public let reach: SenseReach
    /// Host waits must not spend the renewable no-progress window.
    public let seconds: Double
    private let resident: Bool?
    public var isResident: Bool { resident == true }

    public init(kind: Kind, id: String, version: String, source: String, entry: Entry,
                schema: JSONValue = .object([:]), dependencies: [String] = [],
                permissions: [String] = [], reach: SenseReach = SenseReach(), seconds: Double? = nil, resident: Bool = false,
                analysis: Analysis? = nil) {
        self.analysis = analysis
        self.kind = kind; self.id = id; self.version = version; self.source = source; self.entry = entry
        self.schema = schema; self.dependencies = dependencies; self.permissions = permissions; self.reach = reach
        self.seconds = seconds ?? (kind == .sense ? 30 : [.part, .tool, .skill].contains(kind) ? 10 : 60)
        self.resident = resident ? true : nil
        digest = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public var sourceLimit: Int { AbilityStore.sourceLimit }
    public var materialLimit: Int { isPart || kind == .turn ? 4 * 1024 * 1024 : OwnedProgramRunner.inputLimit }
    public var inputLimit: Int { materialLimit }
    public var isPart: Bool { [.part, .tool, .skill].contains(kind) }
    public var storeKind: AbilityStore.Kind? { isPart ? .part : AbilityStore.Kind(rawValue: kind.rawValue) }
    public var analysis: Analysis?
    public var isStrict: Bool { isPart && analysis?.calls.usesStrictVerbs == true }

    public func validate() throws {
        guard !id.isEmpty, !version.isEmpty, seconds.isFinite, seconds > 0,
              source.utf8.count <= sourceLimit,
              digest == SHA256.hash(data: Data(source.utf8)).map({ String(format: "%02x", $0) }).joined(),
              (kind == .sense) == (entry == .sense),
              kind == .sense || kind == .script || entry == .run || isPart && (entry == .face || entry == .verbs) else {
            throw SenseFailure(code: "bad_input", message: "Owned program identity, source, entry or execution limit is invalid.")
        }
    }
}

extension OwnedProgram {
    public static let verbs: Set<String> = ["read", "find", "log", "expect", "expect_fail", "decide", "step"]

}
