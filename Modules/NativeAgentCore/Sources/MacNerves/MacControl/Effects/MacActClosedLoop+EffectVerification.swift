import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacActClosedLoop+EffectVerification.swift` | Compare intended effects and adjudicate checked action evidence; typed text that differs only in letter case arrived, recased by the app; a change only observed (a key's focus, value or selection) is acted with verification not required, never verified |

extension MacActClosedLoop {
    public static func destinationMatchesIntent(
        title: String?,
        intendedTarget: String?
    ) -> Bool? {
        guard let intendedTarget, let title else { return nil }
        let want = TextNormalization.trimmedLowercased(intendedTarget)
        let got = TextNormalization.trimmedLowercased(title)
        guard !want.isEmpty, !got.isEmpty else { return nil }
        return got == want
    }


    public static let navigationVerbs: Set<MacActVerb> = [.open]
    static let unreadableEffect = "The input went out, but the declared effect could not be read back."

    public struct ActClassification: Sendable, Equatable {
        public let status: String
        public let reason: String?
        public let note: String?
        public let readoutOnly: Bool
        public let observedOnly: Bool
        static let readoutOnlyScope = "readout_only"

        public init(status: String, reason: String? = nil, note: String? = nil, readoutOnly: Bool = false, observedOnly: Bool = false) {
            self.status = status
            self.reason = reason
            self.note = note
            self.readoutOnly = readoutOnly || observedOnly
            self.observedOnly = observedOnly
        }

        var receipt: [String: JSONValue] {
            let verification: MotorVerificationState = observedOnly ? .notRequired
                : status == "acted" ? .satisfied : status == "acted_mismatch" ? .failed : .unverified
            return ["status": .string(status), "verified": .bool(verification == .satisfied),
             "verification": .string(verification.rawValue),
             "status_reason": reason.map(JSONValue.string) ?? .null,
             "status_note": note.map(JSONValue.string) ?? .null,
             "verification_evidence": verification == .satisfied ? note.map(JSONValue.string) ?? .null : .null,
             "verification_scope": .string(readoutOnly ? Self.readoutOnlyScope : "declared_effect")]
        }
    }

    enum DeclaredEffect {
        case text(String?)
        case textDigest(String, location: String)
        case placement(MacSavePanelPlacement, String?)
        case selectAll
        case selected
        case state(String?)
        case focus
        case surface(String?)
        case dismissed
        case scroll(owned: ([Int]) -> Bool, paths: [String: [Int]])
        case pointer
    }

    static func verify(
        _ effect: DeclaredEffect,
        value: @autoclosure () -> String? = nil, valueBefore: String? = nil,
        selection: @autoclosure () -> NSRange? = nil,
        selected: Bool? = nil, focused: @autoclosure () -> Bool? = nil,
        surfaceChanged: @autoclosure () -> Bool? = nil, dismissed: @autoclosure () -> Bool? = nil,
        processGone: @autoclosure () -> Bool = false,
        transition: @autoclosure () -> MacWindowSurface.Change? = nil, diff: EffectDiff? = nil,
        pointerOnTarget: @autoclosure () -> Bool? = nil, redactingText: Bool = false,
        press: (before: MacLookFrame, target: MacLookFrameEntry, settled: (ReadoutChange) -> Bool)? = nil,
        destinationJSON: JSONValue? = nil, windowTitleJSON: JSONValue? = nil
    ) -> ActClassification {
        let matches: Bool?
        let readback: String
        var readoutOnly = false
        var mismatch = "The declared effect differs from the target's accessibility state."
        var unobserved = unreadableEffect
        var unobservedReason = "effect_unreadable"
        switch effect {
        case .textDigest(let expected, let location):
            readback = "I read the complete declared text at \(location). The reading is in answer.value."
            mismatch = "The complete text at \(location) differs from the declaration. "
                + (redactingText ? "The reading is withheld because it could be a secret." : "The reading is in answer.value.")
            unobserved = "I couldn't read the complete text at \(location) to check the declaration."
            unobservedReason = "after_predicate_unobserved"
            if let value = value(), !MacScreenViewBuilder.isSecretField(role: "AXTextField", subrole: nil, label: nil, value: value) {
                matches = SHA256Hex.of(utf8: value) == expected
                if matches == false { return ActClassification(status: "acted_mismatch", reason: "after_predicate_mismatch", note: mismatch) }
            } else { matches = nil }
        case .text(let expected):
            readback = "The complete AXValue matches the declared edit."
            guard let expected, let value = value(),
                  !MacScreenViewBuilder.isSecretField(role: "AXTextField", subrole: nil, label: nil, value: value) else {
                return ActClassification(status: "acted_unobserved", reason: expected == nil ? "effect_unreadable" : "text_unread",
                    note: "The input went out, but the complete text value could not be read back.")
            }
            matches = value == expected
            if matches == false {
                let offset = zip(expected.utf16, value.utf16).prefix { $0 == $1 }.count
                func excerpt(_ text: String) -> String {
                    if redactingText { return "[redacted]" }
                    if case .object = MacScreenViewTextRedaction.redactedLegendString(
                        text, valueChars: MacAXLimits.hardValueChars) { return "[redacted]" }
                    let tail = String(decoding: Array(text.utf16.dropFirst(max(0, offset - 1)).prefix(40)), as: UTF16.self)
                    return receiptText(tail) ?? ""
                }
                let quoted = """
                    typed \"\(excerpt(expected))\", it reads \"\(excerpt(value))\" (from UTF-16 offset \(offset); typed length \(expected.utf16.count), read \
                    length \(value.utf16.count))
                    """
                guard let valueBefore, value != valueBefore else {
                    return ActClassification(status: "acted_unobserved",
                        reason: valueBefore == nil ? "text_differs" : "text_unchanged",
                        note: valueBefore == nil
                            ? "The field reads differently from what was typed: \(quoted). Whether the input landed is unknown."
                            : "The field still reads what it read before typing: \(quoted). The input did not show up there.")
                }
                if value.caseInsensitiveCompare(expected) == .orderedSame {
                    return ActClassification(status: "acted", reason: "text_recased",
                        note: "The text arrived, and the app changed its capitalization" + (redactingText ? "." : ": \(quoted)."))
                }
                return ActClassification(status: "acted_changed", reason: "text_changed",
                    note: "The field took the input and now reads differently: \(quoted). Read what it says before typing again.")
            }
        case .placement(let placement, let directory):
            guard placement.matchesDirectory(directory.flatMap(URL.init(string:))) else {
                let wanted = placement.normalizedDirectory
                return ActClassification(status: directory == nil ? "acted_unobserved" : "acted_mismatch",
                    reason: "save_panel_placement_unverified", note: """
                        Directory URL reads \(receiptText(directory) ?? "unavailable"); expected \(receiptText(wanted.absoluteString) ?? "").
                        """)
            }
            return verify(.text(placement.name), value: value(), redactingText: redactingText)
        case .selectAll:
            let value = value(), selection = selection()
            readback = "AXSelectedTextRange covers the complete AXValue."
            matches = value.flatMap { value in selection.map { $0 == NSRange(location: 0, length: value.utf16.count) } }
            if matches == false, let selection, let value {
                return ActClassification(status: "acted_mismatch", reason: "selection_mismatch",
                    note: "AXSelectedTextRange is \(selection.location):\(selection.length); expected 0:\(value.utf16.count).")
            }
        case .selected:
            readback = "The target reads AXSelected:true."
            matches = selected
            if selected == false {
                return ActClassification(status: "acted_mismatch", reason: "selection_mismatch",
                    note: "The target reads AXSelected:false; expected true.")
            }
        case .state(let expected):
            let value = value()
            readback = "The target's AXValue matches the declared state."
            matches = expected.flatMap { expected in value.map { $0 == expected } }
            if matches == false, let expected, let value {
                return ActClassification(status: "acted_mismatch", reason: "state_mismatch",
                    note: "AXValue reads \"\(receiptText(value) ?? "")\"; expected \"\(receiptText(expected) ?? "")\".")
            }
        case .focus:
            readback = "The target owns accessibility focus in its process and window."
            mismatch = "The target does not own accessibility focus in its process and window."
            matches = focused()
        case .surface(let destination):
            if let change = transition() { return .init(status: "acted", note: change.rawValue) }
            if processGone() { return .init(status: "acted", note: "The target app is no longer running.") }
            if diff?.modalAppeared == true { return .init(status: "acted", note: "A modal appeared on the target window.") }
            if diff?.modalDisappeared == true { return .init(status: "acted", note: "The modal containing the pressed control closed.") }
            let surfaceChanged = surfaceChanged()
            readback = surfaceChanged == true ? "Another window of the target app is showing now."
                : press != nil ? "The pressed control's own accessibility content changed."
                : "The target's accessibility surface changed."
            mismatch = "The target's AX surface is unchanged; a surface transition was expected."
            if surfaceChanged == true {
                matches = true
            } else if let press, !Self.positionRoles.contains(press.target.role), let valueBefore, let after = value(), after != valueBefore {
                matches = true
            } else if let press, let diff {
                let evidence = pressEvidence(diff, before: press.before, pressed: press.target,
                                             settled: press.settled)
                readoutOnly = evidence.readoutOnly
                matches = evidence.consequence ? true : nil
                if !evidence.consequence, diff.readoutsChanged.contains(where: { !Self.positionRoles.contains($0.role) }) {
                    unobservedReason = "changed_elsewhere"
                    unobserved = """
                        The press went out and readouts in the window changed after it (readouts_changed), outside the pressed control, so the \
                        change is not proven to be the press's.
                        """
                }
            } else if let diff {
                if diff.windowTitleChanged || diff.windowTitleBecameReadable, let destination,
                   destinationMatchesIntent(title: diff.windowTitleAfter, intendedTarget: destination) == false {
                    return ActClassification(status: "acted_mismatch", reason: "destination_mismatch",
                        note: """
                            The window reads \"\(receiptText(diff.windowTitleAfter, redacted: windowTitleJSON) ?? "")\"; expected destination \
                            \"\(receiptText(destination, redacted: destinationJSON) ?? "")\".
                            """)
                }
                matches = diff.navigated ? true : nil
                if !diff.navigated, diff.diffComparable {
                    unobserved = """
                        The press went out; the target's accessibility surface reads the same, which cannot tell an ignored press from one that changed \
                        nothing.
                        """
                }
            } else { matches = nil }
        case .dismissed:
            if let change = transition(), change != .attached, change != .popover { return .init(status: "acted", note: change.rawValue) }
            let dismissed = dismissed(), processGone = processGone()
            readback = "The target window or modal is no longer present in its process."
            mismatch = "The target window or modal is still present; dismissal was expected."
            matches = processGone || dismissed == true || diff?.modalDisappeared == true
                ? true : dismissed
        case .scroll(let owned, let paths):
            readback = "The target's accessibility scroll state changed."
            mismatch = "The scroll bar reads the same position; a scroll position change was expected."
            let scrollRoles: Set<String> = ["AXScrollBar", "AXValueIndicator"]
            let controls = (diff?.changed ?? []).filter { row in scrollRoles.contains(row.role) && paths[row.handle].map(owned) == true }
                .map { row in row.beforeValue.flatMap { before in row.afterValue.map { $0 != before } } }
            let readouts = (diff?.readoutsChanged ?? []).filter { scrollRoles.contains($0.role) && owned($0.path) }
                .map { row in row.beforeText.flatMap { before in row.afterText.map { $0 != before } } }
            let moved = controls + readouts
            matches = moved.contains(true) ? true : moved.contains(false) ? false : nil
        case .pointer:
            readback = "The system pointer is inside the target's freshly observed bounds."
            mismatch = "The system pointer is outside the target's freshly observed bounds."
            matches = pointerOnTarget()
        }
        return ActClassification(
            status: matches.map { $0 ? "acted" : "acted_mismatch" } ?? "acted_unobserved",
            reason: matches.map { $0 ? nil : "effect_mismatch" } ?? unobservedReason,
            note: matches.map { $0 ? readback : mismatch } ?? unobserved,
            readoutOnly: readoutOnly
        )
    }

    static func receiptText(_ raw: String?, redacted: JSONValue? = nil) -> String? {
        guard let raw else { return nil }
        let value = redacted ?? MacScreenViewTextRedaction.redactedLegendString(
            raw, valueChars: MacAXLimits.hardValueChars
        )
        if case .string(let text) = value { return text }
        return "[redacted]"
    }
}
