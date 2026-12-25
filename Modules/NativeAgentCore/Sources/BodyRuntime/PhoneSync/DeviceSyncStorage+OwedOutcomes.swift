import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeviceSyncStorage+OwedOutcomes.swift` | The outcomes still owed to the phone, and each message between the two that could not be read |

extension DeviceSyncStorage {
    func owedOutcomes(dataRoot: URL) throws -> ([BridgeMessage], [String]) {
        (try iCloudBridge.owedPublications(dataRoot: dataRoot).filter { iCloudBridge.isOutcomePublication($0.metadata) },
         try Asked.at(dataRoot).unread([.chat]).map(\.place))
    }
}
