import Foundation
import Observation
// Blueprint: | `HeldEdit.swift` | `HeldEdit`: what the user just set, shown in the frame they set it, saved after the edit before it and only while it is the newest, held until the window reads the value the body saved or a later one, or kept with the reason when it is refused |

struct HeldEdit<Value: Equatable & Sendable>: Sendable {
    let id = UUID()
    let value: Value
    var issue: String?
    fileprivate var saving: Task<Void, Never>?

    init(value: Value) { self.value = value }
}

@MainActor
extension AppModel {
    func hold<Value>(_ value: Value, in edits: ReferenceWritableKeyPath<AppModel, [String: HeldEdit<Value>]>, for key: String, action: String,
                     reads: @escaping @MainActor () -> Value?, save: @escaping @MainActor () async throws -> Value) {
        let earlier = self[keyPath: edits][key]?.saving
        var edit = HeldEdit(value: value)
        let id = edit.id
        let newest: @MainActor () -> Bool = { self[keyPath: edits][key]?.id == id }
        edit.saving = Task { @MainActor in
            await earlier?.value
            guard newest() else { return }
            do {
                let saved = try await save()
                let standing = reads()
                for await settled in Observations({ !newest() || reads() == saved || reads() != standing }) where settled { break }
                if newest() { self[keyPath: edits][key] = nil }
            } catch {
                setFailureStatus(error, action: action)
                if newest() { self[keyPath: edits][key]?.issue = statusText }
            }
        }
        self[keyPath: edits][key] = edit
    }
}
