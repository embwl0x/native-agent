import MacNerves
// Blueprint: | `VisionLiveSceneSnapshot.swift` | Dispatcher-local visual continuity snapshot |

struct VisionLiveSceneSnapshot: Sendable, Equatable {
    let identities: [VisionRect: VisionLiveRegionIdentity]
    let temporarilyNotVisible: [VisionLiveOccludedRegion]
}
