import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacControlChange.swift` | `MacControlChange`: what one press did, told from the readings an act already holds: whether it opened a place, the controls that appeared and closed, and each thing beyond opening that it did to the window, its file, its documents or the clipboard; a press whose after could not be read tells nothing and opened nothing |

struct MacControlChange: Sendable {
    let app: String
    let version: String?
    let pressed: MacKnownControl.Place
    let opened: Bool
    let appeared: [MacKnownControl.Place]
    let closed: [MacKnownControl.Place]
    let deeds: [MacKnownControl.Deed]
    let asked: MacKnownControl.Standing?
    let certain: Bool

    var effect: MacKnownControl.Effect {
        .init(opened: opened, appeared: Set(appeared.map(\.handle)), closed: Set(closed.map(\.handle)), deeds: Set(deeds))
    }

    static let mostAppeared = 80
    private static let switchKinds: Set<String> = ["checkbox", "switch", "stepper", "slider"]
    private static let dialogs: Set<String> = ["AXDialog", "AXSystemDialog", "AXSheet"]
    private static let runningRole = "AXProgressIndicator"
    private static let editorRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    init?(_ press: MacFourVerbs.SettledPress, after: MacFourVerbs.Sighting?, now: MacWindowThing?) {
        let before = press.before, was = press.was
        guard let app = before.bundleIdentifier, let window = before.windowKind, let seen = before.percept else { return nil }
        let control: MacLookAffordance?
        lazy var earlier = MacKnownControl.controls(in: seen, window: window, document: was?.file.value)
        switch press.subject {
        case .control(let handle):
            guard let found = seen.affordances.first(where: { $0.handle == handle }),
                  let place = earlier.first(where: { $0.handle == handle }) else { return nil }
            control = found
            pressed = place
        case .command(let path):
            let parts = MacMenuBar.components(path)
            guard parts.count == 2, let last = parts.last, last.hasSuffix("…") || last.hasSuffix("..."),
                  MacMenuBar.selection(path).occurrence == nil else { return nil }
            let name = parts.joined(separator: " › ")
            control = nil
            pressed = .init(window: MacKnownControl.menuBar, handle: MacLookHandle.token(fingerprint: name), name: name, kind: "menu command")
        }
        self.app = app
        version = was?.version ?? now?.version
        guard let after, let shown = after.percept else {
            opened = false
            appeared = []
            closed = []
            deeds = []
            asked = nil
            certain = false
            return
        }

        let stayed = before.pid == after.pid
        let sameWindow = stayed && before.window?.nativeWindow != nil && before.window?.nativeWindow == after.window?.nativeWindow
        let seenWhole = !seen.truncated && seen.affordancesOmitted == 0
        let shownWhole = !shown.truncated && shown.affordancesOmitted == 0
        let had = Set(seen.affordances.map(\.handle)), has = Set(shown.affordances.map(\.handle))
        let later = stayed && seenWhole ? MacKnownControl.controls(in: shown, window: after.windowKind ?? window, document: now?.file.value) : []
        appeared = Array(later.lazy.filter { !sameWindow || !had.contains($0.handle) }.prefix(Self.mostAppeared))
        closed = sameWindow && shownWhole
            ? Array(earlier.lazy.filter { !has.contains($0.handle) }.prefix(Self.mostAppeared)) : []

        var did = Self.facts(was: was, now: now, sameWindow: sameWindow)
        if !stayed { did.insert(.left) }
        if seen.modal != nil, stayed, !sameWindow || shown.modal == nil { did.insert(.answered) }
        if stayed, shown.readouts.contains(where: { $0.role == Self.runningRole }), !seen.readouts.contains(where: { $0.role == Self.runningRole }) {
            did.insert(.started)
        }
        var selected = false
        if sameWindow, let control {
            let still = shown.affordances.first { $0.handle == control.handle }
            selected = still.map { Self.selects(control, now: $0, in: seen) } ?? false
            if let still, !selected, Self.switchKinds.contains(pressed.kind) || pressed.kind == "radio",
               still.value != control.value || still.state != control.state { did.insert(.set) }
            if shown.modal == nil, !shown.truncated {
                if let still, still.label != control.label || control.enabled == true && still.enabled == false { did.insert(.turned) }
                if still == nil, Self.gaveWay(control, in: seen, to: has) { did.insert(.turned) }
            }
            let fields = Dictionary(shown.affordances.map { ($0.handle, $0) }) { first, _ in first }
            if seen.affordances.contains(where: { field in
                guard field.handle != control.handle, Self.editorRoles.contains(field.role), !field.handleAmbiguous, let same = fields[field.handle],
                      !same.handleAmbiguous else { return false }
                return same.value != field.value
            }) { did.insert(.edited) }
        }
        deeds = MacKnownControl.Deed.allCases.filter(did.contains)

        let asks = shown.modal != nil && (seen.modal == nil || !sameWindow)
            || stayed && !sameWindow && [after.window?.role, after.window?.subrole].contains { $0.map(Self.dialogs.contains) == true }
        asked = asks ? was?.standing ?? .init(filed: false, edited: nil) : nil
        certain = was.map { $0.edited.value == false || $0.edited.value == nil && $0.file == .absent } ?? false

        let counted = [was?.windows.value, now?.windows.value, was?.documents.value, now?.documents.value].allSatisfy { $0 != nil } && seenWhole
        if sameWindow {
            opened = counted && shownWhole && (selected || seen.modal == nil && shown.modal != nil || shown.raised > seen.raised)
        } else {
            opened = counted && stayed && before.window?.nativeWindow != nil && after.window?.nativeWindow != nil
        }
    }

    private static func facts(was: MacWindowThing?, now: MacWindowThing?, sameWindow: Bool) -> Set<MacKnownControl.Deed> {
        guard let was, let now else { return [] }
        var did: Set<MacKnownControl.Deed> = []
        if was.running, !now.running { did.insert(.quit) }
        if was.edited.value == false, now.edited.value == true { did.insert(.edited) }
        if was.edited.value == true, now.edited.value == false, sameWindow { did.insert(.saved) }
        if sameWindow, now.file.differs(from: was.file) { did.insert(was.file == .absent ? .saved : .switched) }
        if let earlier = was.documents.value, let count = now.documents.value, count != earlier { did.insert(count > earlier ? .made : .closed) }
        if let earlier = was.windows.value, let count = now.windows.value, count < earlier { did.insert(.closed) }
        if was.clipboard != now.clipboard { did.insert(.copied) }
        return did
    }

    private static func selects(_ control: MacLookAffordance, now still: MacLookAffordance, in seen: MacLookPercept) -> Bool {
        let kind = MacScreenRender.kindName(role: control.role)
        let isTab = kind == "tab" || control.subrole == "AXTabButton"
            || kind == "radio" && seen.landmarks.contains { $0.kind == "tabgroup" && $0.path == Array(control.path.dropLast()) }
        if isTab, still.value != control.value, still.value == "1" { return true }
        return (isTab || !switchKinds.contains(kind) && kind != "radio") && control.selected == false && still.selected == true
    }

    private static func gaveWay(_ control: MacLookAffordance, in seen: MacLookPercept, to has: Set<String>) -> Bool {
        for depth in control.path.indices.reversed() {
            let around = control.path.prefix(depth)
            let beside = seen.affordances.filter { $0.handle != control.handle && $0.path.starts(with: around) }
            if !beside.isEmpty { return beside.contains { has.contains($0.handle) } }
        }
        return false
    }
}
