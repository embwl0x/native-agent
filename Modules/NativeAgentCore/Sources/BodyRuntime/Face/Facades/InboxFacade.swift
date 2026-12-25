import Foundation
import NativeAgentShared
import Observation
import SenseCore
// Blueprint: | `InboxFacade.swift` | Read the Inbox rows ForPerson holds and own the Inbox page's change reader |

@MainActor
@Observable
public final class InboxFacade {
    public nonisolated let dataRoot: URL
    @ObservationIgnored var faceChanges: Task<Void, Never>?

    isolated deinit { faceChanges?.cancel() }

    public nonisolated init(dataRoot: URL) { self.dataRoot = dataRoot }

    public nonisolated func list() async throws -> [InboxItemRecord] {
        try await ForPerson.at(dataRoot).inbox()
    }
}
