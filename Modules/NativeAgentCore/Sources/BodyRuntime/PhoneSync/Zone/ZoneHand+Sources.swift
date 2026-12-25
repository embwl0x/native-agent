import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ZoneHand+Sources.swift` | What a phone row reads from outside its conversation, when a signal says it may differ: the conversations whose rows show a card, or name a Desk item by another title than it has now, are laid again, and so is the one being laid |

extension ZoneHand {
    func cardsMayDiffer() {
        lookAgain(atRowsNaming: "\"card\"") { source, _ in
            if case .card = source { true } else { false }
        }
    }

    func titlesMayDiffer() async {
        guard let road, let api = try? sync.owner, let now = await api.phoneDeskTitles(), self.road === road, now != titles else { return }
        titles = now
        lookAgain(atRowsNaming: "\"title\"") { source, before in
            guard case .title(let handle) = source else { return false }
            return PhoneSources.title(handle, in: now) != before
        }
    }

    private func lookAgain(atRowsNaming kind: String, where differs: (PhoneSources.Source, String) -> Bool) {
        if let laying { changed(session: laying) }
        do {
            for (session, from) in try road?.store.drawn(naming: kind) ?? [] where !dirty.contains(session) {
                if PhoneSources.Drawn(from)?.read.contains(where: { differs($0.key, $0.value) }) == true { changed(session: session) }
            }
        } catch { nativeLog("[iCloudBridge] what the phone's rows were drawn from could not be read: %@", error.localizedDescription) }
    }
}
