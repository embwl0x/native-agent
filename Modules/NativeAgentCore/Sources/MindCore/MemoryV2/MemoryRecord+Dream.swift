import Foundation
import PersistenceCore
// Blueprint: | `MemoryRecord+Dream.swift` | Eligibility for dream evidence, including corrections |

extension MemoryRecord {
    package func mayDream(trust: MemoryDataProvenance.TrustRead) -> Bool {
        (status ?? "active") == "active" && MemoryLifecycle.isRecallEligible(lifecycle) && !hasEnded()
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !MemoryStorage.metadataFlag(extras, MemoryStorage.pendingAdmissionKey)
            && MemoryDataProvenance.sources(in: extras, trust: trust).isEmpty
    }
}
