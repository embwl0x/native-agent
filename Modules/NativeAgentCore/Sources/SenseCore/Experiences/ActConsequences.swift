import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `ActConsequences.swift` | The exact change made by a dispatch and its observation meet on the act, before or after its birth. A source with a saved reading can recognize a write across a restart. |

package final class ActConsequences: TurnPart, Sendable {
    package static let unset: ActConsequences? = nil

    package struct Change: Hashable, Sendable {
        let source: String
        let key: String

        package init(_ source: String, object: String, version: String) {
            self.source = source
            key = SHA256Hex.of(utf8: "\(object.utf8.count):" + object + version)
        }

        var made: Experience.Ref { .init(source: "made:" + source, id: key) }
        var seen: Experience.Ref { .init(source: "consequence:" + source, id: key) }
    }

    package struct Mark: Sendable {
        private let owner: ActConsequences
        private let change: Change

        fileprivate init(_ owner: ActConsequences, _ change: Change) {
            self.owner = owner
            self.change = change
        }

        @discardableResult
        package func recognizes(_ observation: Change) -> Bool {
            guard observation == change else { return false }
            owner.observed(change)
            return true
        }
    }

    private let root: URL
    private let id: String
    private struct Record {
        var born = false
        var evidence: [Experience.Ref] = []
    }
    private let state = Mutex(Record())
    private static let writing = Mutex<[URL: [Change: ActConsequences]]>([:])

    package init(root: URL, id: String) {
        self.root = root.standardizedFileURL
        self.id = id
    }

    package func mark(_ change: Change) -> Mark { Mark(self, change) }

    package func made(_ change: Change) {
        state.withLock { record in
            guard !record.born, !record.evidence.contains(change.made) else { return }
            Self.writing.withLock { $0[root, default: [:]][change] = self }
            record.evidence.append(change.made)
        }
    }

    package func observed(_ change: Change) {
        state.withLock { record in
            guard !record.evidence.contains(change.seen) else { return }
            record.evidence.append(change.seen)
            if record.born {
                ExperienceStore.record(root, id, [.append([.evidence(change.seen)], to: id)])
            }
        }
    }

    package func record(_ act: Experience) async {
        let (task, made) = state.withLock { record in
            var birth = act
            birth.evidence += record.evidence
            let made = record.evidence.contains { $0.source.hasPrefix("made:") }
            record.born = true
            return (ExperienceStore.record(root, id, [.begin(birth)]), made)
        }
        guard made else { return }
        await task.value
        Self.writing.withLock { writing in
            writing[root] = writing[root]?.filter { $0.value !== self }
        }
    }

    @concurrent package static func recognize(_ changes: Set<Change>, since reading: Date, dataRoot: URL) async throws -> Set<Change> {
        guard !changes.isEmpty else { return [] }
        let live = writing.withLock { $0[dataRoot.standardizedFileURL] ?? [:] }
        var remaining = Dictionary(uniqueKeysWithValues: changes.map { ($0.made, $0) })
        for (change, owner) in live where remaining.removeValue(forKey: change.made) != nil {
            owner.observed(change)
        }
        if !remaining.isEmpty {
            let store = ExperienceStore.at(dataRoot)
            let since = NativeTimestampFormat.fractionalZulu(reading)
            let matches = try await store.reading { db in
                try ExperienceStore.foldReadable(db, matching: """
                    experience.kind = 'act' AND experience.at >= ? AND instr(experience.born, '"made:')
                    """, arguments: [since], order: "experience.at DESC, experience.rowid DESC")
            }
            for row in matches.unreadable { ExperienceStore.log("Act could not be read: %@", row.cause.localizedDescription) }
            for act in matches.experiences {
                for ref in act.evidence {
                    guard let change = remaining.removeValue(forKey: ref) else { continue }
                    if !act.evidence.contains(change.seen) {
                        ExperienceStore.record(dataRoot, act.id, [.append([.evidence(change.seen)], to: act.id)])
                    }
                }
            }
        }
        return changes.subtracting(remaining.values)
    }
}
