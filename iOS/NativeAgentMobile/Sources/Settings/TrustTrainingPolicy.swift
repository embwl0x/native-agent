// Blueprint: | `TrustTrainingPolicy.swift` | Received training consent and activity policy |

struct TrustTrainingPolicy: Decodable, Hashable, Sendable {
    var dreamScheduler: Bool?

    enum CodingKeys: String, CodingKey {
        case dreamScheduler
        case dream_scheduler
    }

    init(dreamScheduler: Bool? = nil) {
        self.dreamScheduler = dreamScheduler
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dreamScheduler = try c.decodeIfPresent(Bool.self, forKey: .dreamScheduler)
            ?? c.decodeIfPresent(Bool.self, forKey: .dream_scheduler)
    }
}
