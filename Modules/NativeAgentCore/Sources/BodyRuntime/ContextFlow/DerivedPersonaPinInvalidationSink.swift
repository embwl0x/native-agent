import Foundation
import NativeAgentCore
// Blueprint: | `DerivedPersonaPinInvalidationSink.swift` | Invalidate derived pins when persona sources change |

public struct DerivedPersonaPinInvalidationSink: DerivedStateInvalidationSink {
    let dataRoot: URL

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    public func sourceDidChange(_ changes: [DerivedSourceChange]) async {
        if let primary = await ContextFlowInvalidationRelay.shared.current() {
            await primary.sourceDidChange(changes)
        }
        guard changes.contains(where: {
            $0.namespace == "persona"
                && REMProposalStore.supportsProposalTarget($0.stableID)
        }) else { return }
        await REMPinRebuildCoalescer.shared.requestRebuild(dataRoot: dataRoot)
    }
}
