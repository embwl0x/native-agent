import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `iCloudBridge+Senses.swift` | What a phone's own record says of its senses: each reading not known yet kept in the order it was taken, so the morning's first movement stays, and the newest of a sense told to the agent when it changed, with its age when it is old |

extension iCloudBridge {
    private nonisolated static let told: Set<PhoneSenseEvent.Source> = [.charging, .focus, .headphones, .network, .motion]

    func takeSenses(_ senses: [PhoneSenseEvent]) async {
        guard !senses.isEmpty, isSetUp, !phonePairedElsewhere else { return }
        let root = sync.dataRoot
        do {
            try await sync.storage.perform {
                let held = try PhoneSenseHistory.read(root), known = Set(held.map(\.id))
                let fresh = senses.filter { $0.isValid && !known.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }
                guard !fresh.isEmpty else { return }
                let lastInput = MacPersonInput.lastInput
                for event in fresh {
                    try PhoneSenseHistory.record(event, dataRoot: root) { PersonPresence.firstMovement(in: $0, after: lastInput) }
                }
                for source in Self.told { Self.tellChange(of: source, in: fresh, after: held, root) }
            }
        } catch {
            syncStatus = "iPhone sense readings could not be saved: \(error.localizedDescription)"
            nativeLog("[iCloudBridge] phone sense readings were not kept: %@", error.localizedDescription)
        }
    }

    private nonisolated static func newest(_ source: PhoneSenseEvent.Source, in events: [PhoneSenseEvent]) -> PhoneSenseEvent? {
        events.filter { $0.source == source && !$0.isSetup && !known($0).isEmpty }.max { $0.timestamp < $1.timestamp }
    }

    private nonisolated static func known(_ reading: PhoneSenseEvent) -> String {
        reading.value.split(separator: "+").filter { $0 != "unknown" }.joined(separator: "+")
    }

    private nonisolated static func tellChange(of source: PhoneSenseEvent.Source, in fresh: [PhoneSenseEvent], after held: [PhoneSenseEvent], _ root: URL) {
        guard let event = newest(source, in: fresh) else { return }
        if let previous = newest(source, in: held) {
            guard event.timestamp > previous.timestamp, known(event) != known(previous) else { return }
        }
        if source == .motion, let transition = PersonPresence.read(dataRoot: root).transition,
           !transition.here, transition.since == event.timestamp { return }
        let isFresh = (0...PhoneSenseHistory.freshFor).contains(Date().timeIntervalSince(event.timestamp))
        Attention.post(Happening(.world, subject: "phone:" + source.rawValue, door: "phone",
            words: (isFresh ? "" : "Reading at \(event.timestamp.formatted(.iso8601)); current unknown. ") + PhoneSenseHistory.observationLine(event),
            once: "phone:" + source.rawValue + ":" + event.value + ":" + String(event.timestamp.timeIntervalSince1970)), dataRoot: root)
    }
}
