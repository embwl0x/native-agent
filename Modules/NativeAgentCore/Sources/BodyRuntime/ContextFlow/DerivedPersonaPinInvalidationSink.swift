import Foundation
import NativeAgentCore
// Blueprint: | `DerivedPersonaPinInvalidationSink.swift` | Invalidate derived pins when persona sources change |

/// Persona invalidation rebuilds REM pins even when Context Flow is off or unavailable.
public struct DerivedPersonaPinInvalidationSink: DerivedStateInvalidationSink {
    let dataRoot: URL

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    public func sourceDidChange(_ changes: [DerivedSourceChange]) async {
        if let primary = await ContextFlowInvalidationRelay.shared.current() {
            await primary.sourceDidChange(changes)
        }
        // REM's proposal target accepts both writer filenames and scaffolder document IDs.
        guard changes.contains(where: {
            $0.namespace == "persona"
                && REMProposalStore.supportsProposalTarget($0.stableID)
        }) else { return }
        await REMPinRebuildCoalescer.shared.requestRebuild(dataRoot: dataRoot)
    }
}
