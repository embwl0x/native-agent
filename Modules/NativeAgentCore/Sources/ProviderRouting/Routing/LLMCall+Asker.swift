import Foundation
import NativeAgentCore
// Blueprint: | `LLMCall+Asker.swift` | `LLMCall.asker`: who a held call belongs to (the run, whether the user asked it, since when if a restart cut it) and how its turn's present account and model are read |

extension ProviderHold {
    public struct Asker: Sendable {
        let run: String
        let person: Bool
        let since: Date?
        let route: (@Sendable () async throws -> ModelAdmission)?

        public init(run: String, person: Bool, since: Date? = nil, route: (@Sendable () async throws -> ModelAdmission)? = nil) {
            self.run = run
            self.person = person
            self.since = since
            self.route = route
        }
    }
}

private enum AskerPart: LLMCallPart { static let unset: ProviderHold.Asker? = nil }

extension LLMCall {
    public var asker: ProviderHold.Asker? {
        get { self[AskerPart.self] }
        set { self[AskerPart.self] = newValue }
    }
}
