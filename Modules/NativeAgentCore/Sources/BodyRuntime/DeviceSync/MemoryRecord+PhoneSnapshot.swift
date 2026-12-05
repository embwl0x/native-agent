import struct NativeAgentShared.MemoryRecord
import MindCore
// Blueprint: | `MemoryRecord+PhoneSnapshot.swift` | Phone reading copy initialized from the canonical memory record. |

extension MemoryRecord {
    init(phoneRow r: MindCore.MemoryRecord) {
        self.init(
            id: r.id, layer: r.layer, text: r.text, sourceRunId: r.sourceRunId,
            importance: r.importance, confidence: r.confidence, status: r.status, pinned: r.pinned, tags: r.tags,
            createdAt: r.createdAt, updatedAt: r.updatedAt
        )
    }
}
