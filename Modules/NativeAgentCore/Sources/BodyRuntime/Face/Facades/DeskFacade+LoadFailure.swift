import Foundation
import DeskCore
// Blueprint: | `DeskFacade+LoadFailure.swift` | `DeskFacade.loadFailure` |

extension DeskFacade {
    public nonisolated static func loadFailure(_ error: any Error) -> String {
        let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleDetail = detail.isEmpty
            ? "The storage read failed without details."
            : detail
        return DeskLaneState<DeskItem>.boundedReason("Couldn't load the bench: \(visibleDetail)")
    }

}
