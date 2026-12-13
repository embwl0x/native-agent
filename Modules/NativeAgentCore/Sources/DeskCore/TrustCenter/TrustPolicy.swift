import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TrustPolicy.swift` | Checked Trust policy decoding and edit revision guard |

extension TrustPolicy {
    public static func requireEditRevision(_ revision: String, policyObject: [String: JSONValue], dataRoot: URL) throws {
        let center = TrustCenter(dataRoot: dataRoot)
        let current = try Self(policyObject: center.normalizedTrustPolicy(saved: policyObject,
            defaults: center.defaultTrustPolicy(), freshInstall: policyObject.isEmpty))
        guard try current.editRevision() == revision else { throw TrustCenterError.policyConflict }
    }
    public init(policyObject: [String: JSONValue]) throws {
        let data = try JSONValue.object(policyObject).serializedData(pretty: false)
        self = try JSONDecoder().decode(TrustPolicy.self, from: data)
    }

}
