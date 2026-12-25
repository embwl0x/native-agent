import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacActClosedLoop+EffectVerification.swift` | Compare intended effects and adjudicate checked action evidence; typed text that differs only in letter case arrived, recased by the app, and what was typed and what it reads are quoted, with where they part and their lengths, only for a field known to hold no secret; a change only observed (the focus, or the caret or value in it) is acted with verification not required, never verified |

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
    static let openedBehindNote = "Another window of the app opened after this and did not come to the front, so it is not proven to be this act's."
    static let unreadableEffect = "What it did could not be seen."

    public struct ActClassification: Sendable, Equatable {
        public let status: String
        public let reason: String?
        public let note: String?
        public let readoutOnly: Bool
        public let observedOnly: Bool
        let isUnattributed: Bool
        static let readoutOnlyScope = "readout_only"
        static let elsewhereScope = "changed_elsewhere"
        static let declaredScope = "declared_effect"

        public init(status: String, reason: String? = nil, note: String? = nil, readoutOnly: Bool = false, observedOnly: Bool = false,
                    isUnattributed: Bool = false) {
            self.status = status
            self.reason = reason
            self.note = note
            self.readoutOnly = readoutOnly || observedOnly
            self.observedOnly = observedOnly
            self.isUnattributed = isUnattributed
        }

        var isProven: Bool { status == "acted" && !isUnattributed }

        var afterAnError: ActClassification {
            guard isUnattributed, status == "acted" else { return self }
            return .init(status: "acted_unobserved", reason: "changed_elsewhere",
                note: "What changed after it is not proven to be this act's: " + (note ?? ""))
        }

        var receipt: [String: JSONValue] {
            let verification: MotorVerificationState = observedOnly ? .notRequired
                : isProven ? .satisfied : status == "acted_mismatch" ? .failed : .unverified
            return ["status": .string(status), "verified": .bool(verification == .satisfied),
             "verification": .string(verification.rawValue),
             "status_reason": reason.map(JSONValue.string) ?? .null,
             "status_note": note.map(JSONValue.string) ?? .null,
             "verification_evidence": verification == .satisfied ? note.map(JSONValue.string) ?? .null : .null,
             "verification_scope": .string(readoutOnly ? Self.readoutOnlyScope : isUnattributed && status == "acted" ? Self.elsewhereScope : Self.declaredScope)]
        }
    }

    enum DeclaredEffect {
        case text(String?)
        case textDigest(String, location: String)
        case folder(URL, shown: MacFilePanel?)
        case selected
        case state(String?)
        case focus
        case surface(String?)
        case dismissed
        case pointer
    }

    static func verify(
        _ effect: DeclaredEffect,
        value: @autoclosure () -> String? = nil, valueBefore: String? = nil,
        selected: Bool? = nil, focused: @autoclosure () -> Bool? = nil,
        openedBehind: @autoclosure () -> Bool? = nil, dismissed: @autoclosure () -> Bool? = nil,
        processGone: @autoclosure () -> Bool = false,
        transition: @autoclosure () -> MacWindowSurface.Change? = nil, diff: EffectDiff? = nil,
        pointerOnTarget: @autoclosure () -> Bool? = nil, redactingText: @autoclosure () -> Bool = false,
        press: (before: MacLookFrame, target: MacLookFrameEntry, settled: (ReadoutChange) -> Bool)? = nil,
        destinationJSON: JSONValue? = nil, windowTitleJSON: JSONValue? = nil
    ) -> ActClassification {
        let matches: Bool?
        let readback: String
        var readoutOnly = false
        var isUnattributed = false
        var mismatch = "It does not read as asked."
        var unobserved = unreadableEffect
        var unobservedReason = "effect_unreadable"
        switch effect {
        case .textDigest(let expected, let location):
            readback = "I read the complete declared text at \(location). The reading is in answer.value."
            mismatch = "The complete text at \(location) differs from the declaration. "
                + (redactingText() ? "The reading is withheld because it could be a secret." : "The reading is in answer.value.")
            unobserved = "I couldn't read the complete text at \(location) to check the declaration."
            unobservedReason = "after_predicate_unobserved"
            if let value = value(), !MacScreenViewBuilder.isSecretField(role: "AXTextField", subrole: nil, label: nil, value: value) {
                matches = SHA256Hex.of(utf8: value) == expected
                if matches == false { return ActClassification(status: "acted_mismatch", reason: "after_predicate_mismatch", note: mismatch) }
            } else { matches = nil }
        case .text(let expected):
            readback = "The field holds exactly what was asked."
            let read = value()
            if read == nil, valueBefore != nil {
                return ActClassification(status: "acted_unobserved", reason: "text_lost",
                    note: "The field's text was readable before this and is not now, so how much of it went in is unknown.")
            }
            guard let expected, let value = read,
                  !MacScreenViewBuilder.isSecretField(role: "AXTextField", subrole: nil, label: nil, value: value) else {
                return ActClassification(status: "acted_unobserved", reason: "text_unread",
                    note: "The field's text could not be read after it.")
            }
            matches = value == expected
            if matches == false {
                let offset = zip(expected.utf16, value.utf16).prefix { $0 == $1 }.count
                let isWithheld = redactingText() || [expected, value].contains { text in
                    if case .object = MacScreenViewTextRedaction.redactedLegendString(text, valueChars: MacAXLimits.hardValueChars) { true } else { false }
                }
                func excerpt(_ text: String) -> String {
                    let tail = String(decoding: Array(text.utf16.dropFirst(max(0, offset - 1)).prefix(40)), as: UTF16.self)
                    return receiptText(tail) ?? ""
                }
                let quoted = isWithheld ? "" : """
                    : typed \"\(excerpt(expected))\", it reads \"\(excerpt(value))\" (from UTF-16 offset \(offset); typed length \(expected.utf16.count), read \
                    length \(value.utf16.count))
                    """
                guard let valueBefore, value != valueBefore else {
                    return ActClassification(status: "acted_unobserved",
                        reason: valueBefore == nil ? "text_differs" : "text_unchanged",
                        note: valueBefore == nil
                            ? "The field reads differently from what was typed\(quoted). Whether the input landed is unknown."
                            : "The field still reads what it read before typing\(quoted). The input did not show up there.")
                }
                if value.caseInsensitiveCompare(expected) == .orderedSame {
                    return ActClassification(status: "acted", reason: "text_recased",
                        note: "The text arrived, and the app changed its capitalization\(quoted).")
                }
                return ActClassification(status: "acted_changed", reason: "text_changed",
                    note: "The field took the input and now reads differently\(quoted).")
            }
        case .folder(let folder, let panel):
            guard let panel, let named = panel.place else {
                return ActClassification(status: "acted_unobserved", reason: "folder_unread",
                    note: "The panel's folder could not be read back, so where it points is not known.")
            }
            guard panel.folder != nil || MacFilePanel.names(folder, named) else {
                return ActClassification(status: "acted_unobserved", reason: "folder_unread",
                    note: "The panel's folder control reads \"\(receiptText(named) ?? "")\", and nothing listed there says its path.")
            }
            let place = panel.folder.map { "The panel points at \(receiptText($0.path) ?? "")" } ?? "I can confirm the folder name \"\(receiptText(named) ?? "")\" only"
            guard panel.folder.map({ MacFilePanel.shows($0, asked: folder) }) != false else {
                return ActClassification(status: "acted_mismatch", reason: "folder_mismatch",
                    note: place + ", not \(receiptText(folder.path) ?? "").")
            }
            return ActClassification(status: "acted",
                note: place + (panel.name.map { " and its name field reads \"\(receiptText($0) ?? "")\"" } ?? "") + ".")
        case .selected:
            readback = "It is selected."
            matches = selected
            if selected == false {
                return ActClassification(status: "acted_mismatch", reason: "selection_mismatch",
                    note: "It is not selected.")
            }
        case .state(let expected):
            let value = value()
            readback = "It reads as asked."
            matches = expected.flatMap { expected in value.map { $0 == expected } }
            if matches == false, let expected, let value {
                return ActClassification(status: "acted_mismatch", reason: "state_mismatch",
                    note: "It reads \"\(receiptText(value) ?? "")\", not \"\(receiptText(expected) ?? "")\".")
            }
        case .focus:
            readback = "The keyboard is there."
            mismatch = "The keyboard is not there."
            matches = focused()
        case .surface(let destination):
            if let change = transition() { return .init(status: "acted", note: change.rawValue) }
            if processGone() { return .init(status: "acted", note: "The app is no longer running.") }
            if diff?.modalAppeared == true { return .init(status: "acted", note: "A dialog came up on the window.") }
            if diff?.modalDisappeared == true { return .init(status: "acted", note: "The dialog closed.") }
            readback = press != nil ? "What was pressed reads differently now."
                : "The window shows something else now."
            mismatch = "The window shows what it showed before."
            if let press, !Self.positionRoles.contains(press.target.role), let valueBefore, let after = value(), after != valueBefore {
                matches = true
            } else if let press, let diff {
                let evidence = pressEvidence(diff, before: press.before, pressed: press.target,
                                             settled: press.settled)
                readoutOnly = evidence.readoutOnly
                matches = evidence.consequence ? true : nil
                if !evidence.consequence, diff.readoutsChanged.contains(where: { !Self.positionRoles.contains($0.role) }) {
                    unobservedReason = "changed_elsewhere"
                    unobserved = """
                        Something else in the window reads differently after it, which is not proven to be this press's.
                        """
                }
            } else if let diff {
                if diff.windowTitleChanged || diff.windowTitleBecameReadable, let destination,
                   destinationMatchesIntent(title: diff.windowTitleAfter, intendedTarget: destination) == false {
                    return ActClassification(status: "acted_mismatch", reason: "destination_mismatch",
                        note: """
                            The window reads \"\(receiptText(diff.windowTitleAfter, redacted: windowTitleJSON) ?? "")\"; not \
                            \"\(receiptText(destination, redacted: destinationJSON) ?? "")\".
                            """)
                }
                matches = diff.navigated ? true : nil
                isUnattributed = destinationMatchesIntent(title: diff.windowTitleAfter, intendedTarget: destination) != true
                if !diff.navigated, diff.diffComparable {
                    unobserved = "Nothing I could see changed."
                }
            } else { matches = nil }
            if matches == nil, openedBehind() == true {
                unobservedReason = "opened_behind"
                unobserved = openedBehindNote
            }
        case .dismissed:
            if let change = transition(), change == .gone || change == .detached { return .init(status: "acted", note: change.rawValue) }
            let dismissed = dismissed(), processGone = processGone()
            readback = "It is closed."
            mismatch = "It is still open."
            matches = processGone || dismissed == true || diff?.modalDisappeared == true
                ? true : dismissed
        case .pointer:
            readback = "The pointer is on it."
            mismatch = "The pointer is not on it."
            matches = pointerOnTarget()
        }
        return ActClassification(
            status: matches.map { $0 ? "acted" : "acted_mismatch" } ?? "acted_unobserved",
            reason: matches.map { $0 ? nil : "effect_mismatch" } ?? unobservedReason,
            note: matches.map { $0 ? readback : mismatch } ?? unobserved,
            readoutOnly: readoutOnly, isUnattributed: isUnattributed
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
