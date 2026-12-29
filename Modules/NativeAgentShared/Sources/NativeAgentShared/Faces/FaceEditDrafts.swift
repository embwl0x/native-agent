import Foundation
import Observation
// Blueprint: | `FaceEditDrafts.swift` | Draft values, their origin and baseline, and acceptance of the exact edit read back |

public protocol FaceDraftWords { var draftWords: String? { get } }

@MainActor @Observable public final class FaceEditDrafts {
    struct Origin: Equatable {
        let revision: String?
        let showing: String?
        var form: FaceItemID? = nil
    }
    @ObservationIgnored var emptied: (() -> Void)?

    @MainActor @Observable final class DraftCell {
        let origin: Origin?
        var edit: (value: Any, baseline: Any, revision: UUID)

        init(value: Any, baseline: Any, origin: Origin?) {
            self.origin = origin
            edit = (value, baseline, UUID())
        }
    }

    @ObservationIgnored private var cells: [String: DraftCell] = [:]

    private subscript(_ subject: String) -> DraftCell? {
        get {
            access(keyPath: \.[subject])
            return cells[subject]
        }
        set {
            withMutation(keyPath: \.hasEdits) {
                withMutation(keyPath: \.[subject]) { cells[subject] = newValue }
            }
        }
    }

    var hasEdits: Bool {
        access(keyPath: \.hasEdits)
        return !cells.isEmpty
    }
    func subjects(in form: FaceItemID) -> [String] {
        access(keyPath: \.hasEdits)
        return cells.compactMap { $0.value.origin?.form == form ? $0.key : nil }
    }
    func origin(_ subject: String) -> Origin? { self[subject]?.origin }
    func revision(_ subject: String) -> UUID? { self[subject]?.edit.revision }
    var words: [String] {
        func text(_ value: Any) -> String? {
            (value as? String) ?? (value as? PartFace.Value)?.stringValue ?? (value as? any FaceDraftWords)?.draftWords
        }
        return cells.sorted { $0.key < $1.key }.compactMap { _, cell in
            guard let words = text(cell.edit.value), !words.isEmpty else { return nil }
            if !(cell.edit.value is any FaceDraftWords), words == text(cell.edit.baseline) { return nil }
            return words
        }
    }
    public init() {}

    public func value<Value>(_ subject: String, seed: @autoclosure () -> Value) -> Value {
        (self[subject]?.edit.value as? Value) ?? seed()
    }

    public func baseline<Value>(_ subject: String, seed: Value) -> Value {
        (self[subject]?.edit.baseline as? Value) ?? seed
    }

    public func set<Value>(_ value: Value, for subject: String, baseline: Value? = nil) {
        set(value, for: subject, baseline: baseline, origin: nil)
    }

    func set<Value>(_ value: Value, for subject: String, baseline: Value?, origin: Origin?) {
        if let cell = cells[subject] {
            cell.edit = (value, cell.edit.baseline, UUID())
        } else {
            self[subject] = DraftCell(value: value, baseline: baseline ?? value, origin: origin)
        }
    }

    func accept<Value>(_ subject: String, revision: UUID?, saved: Value) {
        guard let cell = cells[subject] else { return }
        let draft = cell.edit
        if draft.revision == revision { clear(subject) }
        else { cell.edit = (draft.value, saved, draft.revision) }
    }

    public func clear(_ subject: String) {
        guard cells[subject] != nil else { return }
        self[subject] = nil
        if cells.isEmpty { emptied?() }
    }
}
