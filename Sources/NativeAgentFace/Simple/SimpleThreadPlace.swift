import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `SimpleThreadPlace.swift` | `SimpleThreadPlace`: where the user is in one agent's or helper's thread and the document open over it, kept with the window while the thread itself is not drawn |

@MainActor @Observable
final class SimpleThreadPlace {
    struct Run: Identifiable {
        let id: String
    }
    var run: Run?
    func openRun(_ entry: String) { run = Run(id: entry) }
    @ObservationIgnored var line: String?
    @ObservationIgnored let transcript = TranscriptDocumentHandle()
}

@MainActor
extension AppModel {
    func threadPlace(_ contact: String) -> SimpleThreadPlace {
        if let place = threadPlaces[contact] { return place }
        let place = SimpleThreadPlace()
        threadPlaces[contact] = place
        return place
    }

    func openingRun(of thread: ShellPane) -> ShellPane {
        guard case .helper(let id, let entry?) = thread else { return thread }
        threadPlace("bot:" + id).openRun(entry)
        return .helper(id)
    }
}
