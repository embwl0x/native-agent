import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ProviderRouting
import MacNerves
import SenseCore
// Blueprint: | `TurnRunner+ToolDispatching.swift` | `TurnRunner`: `makeTracedGatedDispatcher` |

extension TurnRunner {
    func makeTracedGatedDispatcher(
        fileAccess: String,
        verifiedSessionId: String?, work: ChatTurnWork
    ) -> any ToolDispatchClient {
        makeGatedToolDispatchClient(
            tools: tools, jobStore: engine.jobStore,
            fileAccess: fileAccess,
            approvalFiler: approvalFiler,
            approvalTimeoutSeconds: approvalTimeoutSeconds,
            dataRoot: dataRoot,
            verifiedSessionId: verifiedSessionId,
            tracePeerTurn: true, work: work
        )
    }
}
